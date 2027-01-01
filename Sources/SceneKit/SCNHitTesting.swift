// Hit testing on the CPU: a ray or a segment against the triangles, lines and
// points of every geometry element below a node, in world space.
//
// Apple documents the options and their defaults, and what a result carries.
// Where it is silent, these are the choices made here:
//
// - Front faces wind counter-clockwise, as in SceneKit's drawing and its
//   built-in shapes; LAD's front-view picking tests hit triangles wound that
//   way with the default back-face culling
//   (Apps/LAD/Upstream/Tests/LADTests/ViewportNearestHitTests.swift). A
//   face's side is judged in the scene's coordinates, so a mirrored node's
//   faces turn round, as the GPU sees them.
// - Back-face culling follows each element's material, the one that draws it
//   (`materials[i % materials.count]`): a double-sided material's faces are
//   hit from both sides, and a material that culls front faces is hit only
//   from behind. LAD relies on this: its section caps are double-sided and
//   must stop a pick from either side (CADViewportSectionRendering.swift,
//   ViewportSectionPickingTests.swift).
// - A line or a point is hit when the ray passes within a tolerance of it.
//   Apple documents none. A renderer's hit test uses one pixel: the extent
//   of a pixel at the depth where the ray passes. A segment test, which has
//   no pixels, uses a thousandth of the segment's length. The point hit on a
//   line is the nearest point of the line; its normal points from the line
//   towards the ray, square to the line; a point's normal points back along
//   the ray. Back-face culling does not apply to them.
// - `boundingBoxOnly` hits the geometry's bounding box (an assigned one if
//   set) where the ray crosses its surface: where it enters, or where it
//   leaves when it starts inside. The normal is the face's; the geometry and
//   face indices are 0 and there are no texture coordinates.
// - Results at equal distances are in the order of the nodes in the tree,
//   parent before children, then of the element, then of the primitive.
// - The deprecated keys win over `searchMode` when present, as LAD found of
//   SceneKit ("The deprecated sortResults option overrides nearest-hit
//   ordering, even with searchMode.closest", Viewport.swift): with
//   `firstFoundOnly` true the first result found; otherwise every result,
//   sorted nearest first unless `sortResults` is false, in which case they
//   come in the order found.
// - An option whose value cannot be read as the documented type has its
//   default. `ignoreLightArea` has nothing to act on: lights here have no
//   area to hit.
// - The normal reported for a triangle is the one its vertices' normals
//   give at the point, when the geometry has normals, else the face's own.
//   It is not turned towards the ray.
//
// Each geometry's triangles are kept in a bounding-volume hierarchy, built
// the first time a ray reaches the geometry's bounding box and kept until its
// sources or elements change, as SceneKit builds its own acceleration
// structure on the first surface ray (LAD's profile test measures that cost
// apart, ViewportInteractionProfileTests.swift).

import ShimSupport

// MARK: Options

/// The options of a hit test, read from the dictionary keyed by the raw
/// values of SCNHitTestOption, with Apple's defaults.
struct HitTestOptions {
    enum Search: Equatable {
        /// The nearest result only.
        case closest
        /// The first result found.
        case first
        /// Every result, sorted nearest first or in the order found.
        case all(sorted: Bool)
    }

    var search = Search.closest
    var clipToZRange = true
    var backFaceCulling = true
    var boundingBoxOnly = false
    var ignoreChildNodes = false
    var rootNode: SCNNode?
    var ignoreHiddenNodes = true
    var categoryBitMask = -1

    init(_ options: [String: Any]?) {
        guard let options else { return }
        func bool(_ key: SCNHitTestOption) -> Bool? { options[key.rawValue].flatMap(Self.bool) }
        clipToZRange = bool(.clipToZRange) ?? clipToZRange
        backFaceCulling = bool(.backFaceCulling) ?? backFaceCulling
        boundingBoxOnly = bool(.boundingBoxOnly) ?? boundingBoxOnly
        ignoreChildNodes = bool(.ignoreChildNodes) ?? ignoreChildNodes
        ignoreHiddenNodes = bool(.ignoreHiddenNodes) ?? ignoreHiddenNodes
        rootNode = options[SCNHitTestOption.rootNode.rawValue] as? SCNNode
        if let mask = options[SCNHitTestOption.categoryBitMask.rawValue].flatMap(Self.int) { categoryBitMask = mask }
        if let value = options[SCNHitTestOption.searchMode.rawValue],
           let mode = (value as? SCNHitTestSearchMode) ?? Self.int(value).flatMap(SCNHitTestSearchMode.init(rawValue:)) {
            switch mode {
            case .closest: search = .closest
            case .all: search = .all(sorted: true)
            case .any: search = .first
            }
        }
        let firstFoundOnly = bool(.firstFoundOnly), sortResults = bool(.sortResults)
        if firstFoundOnly != nil || sortResults != nil {
            search = firstFoundOnly == true ? .first : .all(sorted: sortResults ?? true)
        }
    }

    static func bool(_ value: Any) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        if let flag = value as? Bool { return flag }
        return int(value).map { $0 != 0 }
    }

    static func int(_ value: Any) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        if let number = value as? UInt { return Int(bitPattern: number) }
        if let number = value as? Int32 { return Int(number) }
        if let number = value as? UInt32 { return Int(number) }
        if let number = value as? Int64 { return Int(truncatingIfNeeded: number) }
        if let number = value as? UInt64 { return Int(truncatingIfNeeded: number) }
        return nil
    }
}

// MARK: The bounding-volume hierarchy

/// A binary tree of boxes over a mesh's triangles. Leaves hold up to four
/// triangles. Built by splitting each box's triangles at the middle of their
/// centres along the longest axis; scalar arithmetic throughout, because
/// it runs over every triangle of large meshes.
final class TriangleHierarchy: @unchecked Sendable {
    struct Node {
        var lowX: Float, lowY: Float, lowZ: Float
        var highX: Float, highY: Float, highZ: Float
        /// A leaf's first position in `order`, or an inner node's first child;
        /// the second child follows it.
        var first: Int32
        /// The number of triangles of a leaf; 0 for an inner node.
        var count: Int32
    }

    private static let leafSize = 4

    let nodes: [Node]
    /// Triangle indices, grouped by leaf.
    let order: [Int32]

    init(mesh: GeometryMesh) {
        let count = mesh.triangleCount
        var nodes: [Node] = []
        var order = [Int32](repeating: 0, count: count)
        guard count > 0 else {
            self.nodes = []
            self.order = []
            return
        }
        // Each triangle's box and centre.
        var boxes = [Float](repeating: 0, count: count * 6)
        var centres = [Float](repeating: 0, count: count * 3)
        mesh.positions.withUnsafeBufferPointer { p in
            mesh.triangleVertices.withUnsafeBufferPointer { v in
                boxes.withUnsafeMutableBufferPointer { b in
                    centres.withUnsafeMutableBufferPointer { c in
                        order.withUnsafeMutableBufferPointer { o in
                            for t in 0..<count {
                                o[t] = Int32(t)
                                let a = Int(v[t * 3]) * 3, bb = Int(v[t * 3 + 1]) * 3, cc = Int(v[t * 3 + 2]) * 3
                                for axis in 0..<3 {
                                    let x = p[a + axis], y = p[bb + axis], z = p[cc + axis]
                                    let low = min(x, min(y, z)), high = max(x, max(y, z))
                                    b[t * 6 + axis] = low
                                    b[t * 6 + 3 + axis] = high
                                    c[t * 3 + axis] = (low + high) * 0.5
                                }
                            }
                        }
                    }
                }
            }
        }
        nodes.reserveCapacity(2 * (count / Self.leafSize + 1))
        nodes.append(Node(lowX: 0, lowY: 0, lowZ: 0, highX: 0, highY: 0, highZ: 0, first: 0, count: 0))
        var work: [(node: Int, start: Int, count: Int)] = [(0, 0, count)]
        boxes.withUnsafeBufferPointer { b in
            centres.withUnsafeBufferPointer { c in
                order.withUnsafeMutableBufferPointer { o in
                    while let item = work.popLast() {
                        var low: (Float, Float, Float) = (.infinity, .infinity, .infinity)
                        var high: (Float, Float, Float) = (-.infinity, -.infinity, -.infinity)
                        var centreLow = low, centreHigh = high
                        for position in item.start..<(item.start + item.count) {
                            let t = Int(o[position])
                            low = (min(low.0, b[t * 6]), min(low.1, b[t * 6 + 1]), min(low.2, b[t * 6 + 2]))
                            high = (max(high.0, b[t * 6 + 3]), max(high.1, b[t * 6 + 4]), max(high.2, b[t * 6 + 5]))
                            let x = c[t * 3], y = c[t * 3 + 1], z = c[t * 3 + 2]
                            centreLow = (min(centreLow.0, x), min(centreLow.1, y), min(centreLow.2, z))
                            centreHigh = (max(centreHigh.0, x), max(centreHigh.1, y), max(centreHigh.2, z))
                        }
                        // Pad so that Float rounding in the ray test cannot
                        // let a ray slip past a face lying on the box.
                        let pad = 1e-5 * max(high.0 - low.0, high.1 - low.1, high.2 - low.2,
                                             abs(low.0), abs(low.1), abs(low.2), abs(high.0), abs(high.1), abs(high.2))
                            + Float.leastNormalMagnitude
                        var node = Node(lowX: low.0 - pad, lowY: low.1 - pad, lowZ: low.2 - pad,
                                        highX: high.0 + pad, highY: high.1 + pad, highZ: high.2 + pad,
                                        first: Int32(item.start), count: Int32(item.count))
                        let extent = (centreHigh.0 - centreLow.0, centreHigh.1 - centreLow.1, centreHigh.2 - centreLow.2)
                        let axis = extent.0 >= extent.1 && extent.0 >= extent.2 ? 0 : (extent.1 >= extent.2 ? 1 : 2)
                        let span = axis == 0 ? extent.0 : (axis == 1 ? extent.1 : extent.2)
                        guard item.count > Self.leafSize, span > 0 else {
                            nodes[item.node] = node
                            continue
                        }
                        let split = axis == 0 ? centreLow.0 + extent.0 * 0.5
                            : (axis == 1 ? centreLow.1 + extent.1 * 0.5 : centreLow.2 + extent.2 * 0.5)
                        // Partition: centres below the split first.
                        var lowerEnd = item.start, upper = item.start + item.count - 1
                        while lowerEnd <= upper {
                            if c[Int(o[lowerEnd]) * 3 + axis] < split {
                                lowerEnd += 1
                            } else {
                                o.swapAt(lowerEnd, upper)
                                upper -= 1
                            }
                        }
                        if lowerEnd == item.start || lowerEnd == item.start + item.count {
                            lowerEnd = item.start + item.count / 2
                        }
                        let child = nodes.count
                        node.first = Int32(child)
                        node.count = 0
                        nodes[item.node] = node
                        nodes.append(node)
                        nodes.append(node)
                        work.append((child + 1, lowerEnd, item.start + item.count - lowerEnd))
                        work.append((child, item.start, lowerEnd - item.start))
                    }
                }
            }
        }
        self.nodes = nodes
        self.order = order
    }

    /// The parameter at which the ray enters a node's box within
    /// [tMin, tMax], or nil when it misses.
    @inline(__always)
    private static func entry(_ node: Node, _ ray: FloatRay, _ tMin: Float, _ tMax: Float) -> Float? {
        let x1 = (node.lowX - ray.ox) * ray.ix, x2 = (node.highX - ray.ox) * ray.ix
        let y1 = (node.lowY - ray.oy) * ray.iy, y2 = (node.highY - ray.oy) * ray.iy
        let z1 = (node.lowZ - ray.oz) * ray.iz, z2 = (node.highZ - ray.oz) * ray.iz
        let enter = max(max(min(x1, x2), min(y1, y2)), max(min(z1, z2), tMin))
        let exit = min(min(max(x1, x2), max(y1, y2)), min(max(z1, z2), tMax))
        return enter <= exit * (1 + 1e-5 as Float) + 1e-30 ? enter : nil
    }

    /// A ray in Float with its direction inverted, for box tests.
    struct FloatRay {
        var ox: Float, oy: Float, oz: Float
        var ix: Float, iy: Float, iz: Float

        init(origin: SIMD3<Double>, direction: SIMD3<Double>) {
            ox = Float(origin.x); oy = Float(origin.y); oz = Float(origin.z)
            func inverse(_ value: Double) -> Float {
                let inverted = 1 / (value == 0 ? 1e-300 : value)
                return Float(max(-1e30, min(1e30, inverted)))
            }
            ix = inverse(direction.x); iy = inverse(direction.y); iz = inverse(direction.z)
        }
    }

    /// Calls `visit` with the triangles in the boxes the ray passes through
    /// for parameters in [tMin, limit], nearer boxes first. `visit` may
    /// lower the limit it is passed, so that a search for the nearest hit
    /// narrows as it goes, and returns true to stop.
    func traverse(origin: SIMD3<Double>, direction: SIMD3<Double>, tMin: Double, limit: Double,
                  visit: (Int, inout Double) -> Bool) {
        guard !nodes.isEmpty else { return }
        var limit = limit
        let ray = FloatRay(origin: origin, direction: direction)
        let low = Float(tMin) - 1e-6 * max(1, abs(Float(tMin)))
        func high() -> Float {
            limit.isInfinite ? .infinity : Float(limit) + 1e-6 * max(1, abs(Float(limit)))
        }
        guard Self.entry(nodes[0], ray, low, high()) != nil else { return }
        var stack: [(index: Int32, entry: Float)] = [(0, low)]
        stack.reserveCapacity(64)
        nodes.withUnsafeBufferPointer { nodes in
            order.withUnsafeBufferPointer { order in
                while let (index, enteredAt) = stack.popLast() {
                    let limitNow = high()
                    if enteredAt > limitNow { continue }
                    let node = nodes[Int(index)]
                    if node.count > 0 {
                        for position in Int(node.first)..<Int(node.first + node.count) {
                            if visit(Int(order[position]), &limit) { return }
                        }
                        continue
                    }
                    let a = node.first, b = node.first + 1
                    let entryA = Self.entry(nodes[Int(a)], ray, low, limitNow)
                    let entryB = Self.entry(nodes[Int(b)], ray, low, limitNow)
                    switch (entryA, entryB) {
                    case let (ta?, tb?):
                        // The nearer box is searched first: pushed last.
                        if ta <= tb { stack.append((b, tb)); stack.append((a, ta)) }
                        else { stack.append((a, ta)); stack.append((b, tb)) }
                    case let (ta?, nil): stack.append((a, ta))
                    case let (nil, tb?): stack.append((b, tb))
                    case (nil, nil): break
                    }
                }
            }
        }
    }
}

// MARK: The search

/// One hit found, before it becomes an SCNHitTestResult.
private struct HitCandidate {
    var t: Double
    var nodeSequence: Int
    var geometryIndex: Int
    var faceIndex: Int
    var node: SCNNode
    var worldTransform: simd_float4x4
    var localPoint: SIMD3<Double>
    var localNormal: SIMD3<Double>
    var texture: SCNHitTestResult.TextureSource?

    /// Orders hits nearest first, then by node, element and primitive.
    func precedes(_ other: HitCandidate) -> Bool {
        if t != other.t { return t < other.t }
        if nodeSequence != other.nodeSequence { return nodeSequence < other.nodeSequence }
        if geometryIndex != other.geometryIndex { return geometryIndex < other.geometryIndex }
        return faceIndex < other.faceIndex
    }
}

/// A hit test of one ray against the nodes at and below a root.
struct SceneHitTest {
    let ray: SceneRay
    let options: HitTestOptions

    private var found: [HitCandidate] = []
    private var best: HitCandidate?
    private var stopped = false

    init(ray: SceneRay, options: HitTestOptions) {
        self.ray = ray
        self.options = options
    }

    /// The results of searching `root` and, unless the options leave them
    /// out, the nodes below it. Reads the scene under SCNTransaction's lock
    /// and changes nothing in it.
    static func results(ray: SceneRay, root: SCNNode, options: HitTestOptions) -> [SCNHitTestResult] {
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        var test = SceneHitTest(ray: ray, options: options)
        test.search(root)
        return test.finish()
    }

    private mutating func search(_ root: SCNNode) {
        guard ray.direction.x.isFinite, ray.direction.y.isFinite, ray.direction.z.isFinite,
              ray.origin.x.isFinite, ray.origin.y.isFinite, ray.origin.z.isFinite,
              simd_length_squared(ray.direction) > 0 else { return }
        if options.ignoreHiddenNodes {
            // A node below a hidden node is hidden too.
            var ancestor: SCNNode? = root
            while let node = ancestor {
                if node._state.shown.isHidden { return }
                ancestor = node._state.shown.parent
            }
        }
        var sequence = 0
        root._walk(worldTransform: root._shownWorldTransform, skippingHidden: options.ignoreHiddenNodes) {
            node, world, stop in
            sequence += 1
            if node._state.shown.categoryBitMask & options.categoryBitMask != 0, let geometry = node._state.shown.geometry {
                testNode(node, geometry, world: world, sequence: sequence)
            }
            // The root is visited first; leaving out its children ends the walk there.
            stop = stopped || options.ignoreChildNodes
        }
    }

    private func finish() -> [SCNHitTestResult] {
        let hits: [HitCandidate]
        switch options.search {
        case .closest: hits = best.map { [$0] } ?? []
        case .first: hits = Array(found.prefix(1))
        case .all(sorted: true): hits = found.sorted { $0.precedes($1) }
        case .all(sorted: false): hits = found
        }
        return hits.map { hit in
            SCNHitTestResult(node: hit.node, geometryIndex: hit.geometryIndex, faceIndex: hit.faceIndex,
                             localCoordinates: SIMD3<Float>(hit.localPoint), localNormal: SIMD3<Float>(hit.localNormal),
                             modelTransform: hit.worldTransform, texture: hit.texture)
        }
    }

    /// The farthest parameter still worth searching.
    private var limit: Double {
        if case .closest = options.search, let best { return best.t }
        return ray.tMax
    }

    private mutating func record(_ hit: HitCandidate) {
        switch options.search {
        case .closest:
            if best.map({ hit.precedes($0) }) ?? true { best = hit }
        case .first:
            found.append(hit)
            stopped = true
        case .all:
            found.append(hit)
        }
    }

    // MARK: One node

    private mutating func testNode(_ node: SCNNode, _ geometry: SCNGeometry, world: simd_float4x4, sequence: Int) {
        let model = SceneProjection.double(world)
        let inverse = model.inverse
        let origin = SceneProjection.transform(inverse, ray.origin)
        let direction4 = inverse * SIMD4(ray.direction, 0)
        let direction = SIMD3(direction4.x, direction4.y, direction4.z)
        let base = HitCandidate(t: 0, nodeSequence: sequence, geometryIndex: 0, faceIndex: 0, node: node,
                                worldTransform: world, localPoint: .zero, localNormal: .zero, texture: nil)

        if options.boundingBoxOnly {
            if let box = geometry._measuredBounds(asShown: true), let hit = Self.boxHit(box, origin: origin, direction: direction,
                                                                       tMin: ray.tMin, tMax: limit) {
                var candidate = base
                candidate.t = hit.t
                candidate.localPoint = origin + hit.t * direction
                candidate.localNormal = hit.normal
                record(candidate)
            }
            return
        }

        let values = geometry._state.shown
        let elements = geometry._data(values).elements
        let hasTriangles = elements.contains { $0.primitiveType != .line && $0.primitiveType != .point }
        let hasLinesOrPoints = elements.contains { $0.primitiveType == .line || $0.primitiveType == .point }
        if hasTriangles, !hasLinesOrPoints {
            // Reject early on the box around the vertices, before the mesh and
            // its hierarchy are read or built.
            guard let box = geometry._vertexBounds(values),
                  Self.boxHit(box, origin: origin, direction: direction, tMin: ray.tMin, tMax: limit,
                              padding: 1e-5) != nil else { return }
        }
        let mesh = geometry._mesh(values)
        if mesh.triangleCount > 0 {
            testTriangles(mesh, materials: values.materials, base: base, model: model, origin: origin, direction: direction)
        }
        if stopped { return }
        if !mesh.lines.isEmpty || !mesh.points.isEmpty {
            testLinesAndPoints(mesh, base: base, model: model, inverse: inverse)
        }
    }

    // MARK: Triangles

    private mutating func testTriangles(_ mesh: GeometryMesh, materials: [SCNMaterial], base: HitCandidate,
                                        model: simd_double4x4, origin: SIMD3<Double>, direction: SIMD3<Double>) {
        let linear = simd_double3x3(columns: (SIMD3(model.columns.0.x, model.columns.0.y, model.columns.0.z),
                                              SIMD3(model.columns.1.x, model.columns.1.y, model.columns.1.z),
                                              SIMD3(model.columns.2.x, model.columns.2.y, model.columns.2.z)))
        let mirrored = linear.determinant < 0
        // Which sides each element's material lets a pick through.
        func culling(_ element: Int) -> (back: Bool, front: Bool) {
            guard options.backFaceCulling else { return (false, false) }
            guard !materials.isEmpty else { return (true, false) }
            let material = materials[element % materials.count]._state.shown
            if material.isDoubleSided { return (false, false) }
            return material.cullMode == .back ? (true, false) : (false, true)
        }
        var cullings: [Int32: (back: Bool, front: Bool)] = [:]
        let hierarchy = mesh.acceleration
        let tMin = ray.tMin
        hierarchy.traverse(origin: origin, direction: direction, tMin: tMin, limit: limit) { triangle, limit in
            let a = mesh.triangleVertices[triangle * 3], b = mesh.triangleVertices[triangle * 3 + 1]
            let c = mesh.triangleVertices[triangle * 3 + 2]
            let pa = mesh.position(a), pb = mesh.position(b), pc = mesh.position(c)
            let edge1 = pb - pa, edge2 = pc - pa
            let p = simd_cross(direction, edge2)
            let determinant = simd_dot(edge1, p)
            guard determinant != 0, determinant.isFinite else { return false }
            // determinant > 0 when the ray meets the counter-clockwise side.
            let front = (determinant > 0) != mirrored
            let element = mesh.triangleElements[triangle]
            let cull: (back: Bool, front: Bool)
            if let known = cullings[element] { cull = known } else { cull = culling(Int(element)); cullings[element] = cull }
            if (front && cull.front) || (!front && cull.back) { return false }
            let inverseDeterminant = 1 / determinant
            let s = origin - pa
            let u = simd_dot(s, p) * inverseDeterminant
            guard u >= 0, u <= 1 else { return false }
            let q = simd_cross(s, edge1)
            let v = simd_dot(direction, q) * inverseDeterminant
            guard v >= 0, u + v <= 1 else { return false }
            let t = simd_dot(edge2, q) * inverseDeterminant
            guard t >= tMin, t <= limit else { return false }
            let weights = SIMD3(1 - u - v, u, v)
            var normal = simd_cross(edge1, edge2)
            if let na = mesh.normal(a), let nb = mesh.normal(b), let nc = mesh.normal(c) {
                let smooth = weights.x * na + weights.y * nb + weights.z * nc
                if simd_length_squared(smooth) > 0 { normal = smooth }
            }
            var hit = base
            hit.t = t
            hit.geometryIndex = Int(element)
            hit.faceIndex = Int(mesh.triangleFaces[triangle])
            hit.localPoint = pa + u * edge1 + v * edge2
            hit.localNormal = simd_normalize(normal)
            hit.texture = SCNHitTestResult.TextureSource(mesh: mesh, vertices: [a, b, c],
                                                         weights: [weights.x, weights.y, weights.z])
            record(hit)
            limit = self.limit
            return stopped
        }
    }

    // MARK: Lines and points

    /// Lines and points are tested in the scene's coordinates, where the
    /// tolerance is measured.
    private mutating func testLinesAndPoints(_ mesh: GeometryMesh, base: HitCandidate, model: simd_double4x4,
                                             inverse: simd_double4x4) {
        let origin = ray.origin, direction = ray.direction
        let a = simd_dot(direction, direction)
        let toLocalNormal = model.transpose
        func localNormal(_ world: SIMD3<Double>) -> SIMD3<Double> {
            let n = toLocalNormal * SIMD4(world, 0)
            let local = SIMD3(n.x, n.y, n.z)
            return simd_length_squared(local) > 0 ? simd_normalize(local) : local
        }
        func clampT(_ t: Double) -> Double { max(ray.tMin, min(limit, t)) }

        for lines in mesh.lines {
            var line = 0
            while line * 2 + 1 < lines.vertices.count {
                defer { line += 1 }
                let i0 = lines.vertices[line * 2], i1 = lines.vertices[line * 2 + 1]
                guard Int(i0) < mesh.vertexCount, Int(i1) < mesh.vertexCount else { continue }
                let p0 = SceneProjection.transform(model, mesh.position(i0))
                let p1 = SceneProjection.transform(model, mesh.position(i1))
                let along = p1 - p0, r = origin - p0
                let e = simd_dot(along, along), b = simd_dot(direction, along)
                let c = simd_dot(direction, r), f = simd_dot(along, r)
                // The closest points of the ray, t, and the line, s.
                var t: Double, s: Double
                if e <= 0 {
                    s = 0
                    t = clampT(-c / a)
                } else {
                    let denominator = a * e - b * b
                    t = clampT(denominator > 0 ? (b * f - c * e) / denominator : ray.tMin)
                    s = (b * t + f) / e
                    if s < 0 { s = 0; t = clampT(-c / a) } else if s > 1 { s = 1; t = clampT((b - c) / a) }
                }
                guard t >= ray.tMin, t <= limit else { continue }
                let onLine = p0 + s * along, onRay = ray.point(at: t)
                guard simd_distance(onLine, onRay) <= ray.tolerance(at: t) else { continue }
                // Square to the line, towards the ray.
                var normal = onRay - onLine
                if simd_length_squared(normal) == 0 {
                    normal = -direction
                    if e > 0 { normal -= simd_dot(normal, along) / e * along }
                    if simd_length_squared(normal) == 0 { normal = -direction }
                }
                var hit = base
                hit.t = t
                hit.geometryIndex = lines.element
                hit.faceIndex = line
                hit.localPoint = SceneProjection.transform(inverse, onLine)
                hit.localNormal = localNormal(simd_normalize(normal))
                hit.texture = SCNHitTestResult.TextureSource(mesh: mesh, vertices: [i0, i1], weights: [1 - s, s])
                record(hit)
                if stopped { return }
            }
        }
        for points in mesh.points {
            for (index, vertex) in points.vertices.enumerated() where Int(vertex) < mesh.vertexCount {
                let point = SceneProjection.transform(model, mesh.position(vertex))
                let t = clampT(simd_dot(point - origin, direction) / a)
                guard t >= ray.tMin, t <= limit,
                      simd_distance(point, ray.point(at: t)) <= ray.tolerance(at: t) else { continue }
                var hit = base
                hit.t = t
                hit.geometryIndex = points.element
                hit.faceIndex = index
                hit.localPoint = mesh.position(vertex)
                hit.localNormal = localNormal(simd_normalize(-direction))
                hit.texture = SCNHitTestResult.TextureSource(mesh: mesh, vertices: [vertex], weights: [1])
                record(hit)
                if stopped { return }
            }
        }
    }

    // MARK: Boxes

    /// Where a ray crosses the surface of a box within [tMin, tMax]: where
    /// it enters, or where it leaves when it starts inside; with the outward
    /// normal of the face crossed. `padding` widens the box by that fraction
    /// of its size, for early rejection.
    static func boxHit(_ box: (min: SIMD3<Float>, max: SIMD3<Float>), origin: SIMD3<Double>, direction: SIMD3<Double>,
                       tMin: Double, tMax: Double, padding: Double = 0) -> (t: Double, normal: SIMD3<Double>)? {
        var low = SIMD3<Double>(box.min), high = SIMD3<Double>(box.max)
        if padding > 0 {
            let size = max(simd_reduce_max(high - low), simd_reduce_max(simd_abs(low)), simd_reduce_max(simd_abs(high)))
            low -= SIMD3(repeating: size * padding)
            high += SIMD3(repeating: size * padding)
        }
        var enter = -Double.infinity, exit = Double.infinity
        var enterAxis = 0, exitAxis = 0
        for axis in 0..<3 {
            let o = origin[axis], d = direction[axis]
            if d == 0 {
                if o < low[axis] || o > high[axis] { return nil }
                continue
            }
            var t1 = (low[axis] - o) / d, t2 = (high[axis] - o) / d
            if t1 > t2 { swap(&t1, &t2) }
            if t1 > enter { enter = t1; enterAxis = axis }
            if t2 < exit { exit = t2; exitAxis = axis }
        }
        guard enter <= exit else { return nil }
        var normal = SIMD3<Double>.zero
        if enter >= tMin, enter <= tMax {
            normal[enterAxis] = direction[enterAxis] > 0 ? -1 : 1
            return (enter, normal)
        }
        if enter < tMin, exit >= tMin, exit <= tMax {
            normal[exitAxis] = direction[exitAxis] > 0 ? 1 : -1
            return (exit, normal)
        }
        return nil
    }
}
