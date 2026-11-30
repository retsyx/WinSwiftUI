// SCNBoundingVolume, and the built-in shapes that are described by a few
// measurements instead of by vertex data: SCNPlane, SCNBox and SCNSphere.
//
// A shape keeps its measurements and knows its bounding box from them. Its
// vertices are built for drawing and hit testing, which belong to the
// renderer; until that exists, asking a shape for its sources or elements
// traps by name.

import ShimSupport

/// Something that occupies a measurable part of space: a node or a geometry.
public protocol SCNBoundingVolume: NSObjectProtocol {
    /// The corners of the smallest box, with sides along the axes, that holds
    /// the object. Assigning a box replaces the measured one.
    var boundingBox: (min: SCNVector3, max: SCNVector3) { get set }

    /// The centre and radius of a sphere that holds the object.
    var boundingSphere: (center: SCNVector3, radius: Float) { get }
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
    open var width: CGFloat = 1
    /// The extent along the Y axis.
    open var height: CGFloat = 1
    /// The number of subdivisions along the X axis.
    open var widthSegmentCount: Int = 1
    /// The number of subdivisions along the Y axis.
    open var heightSegmentCount: Int = 1
    /// The radius of the rounded corners; zero for square corners.
    open var cornerRadius: CGFloat = 0
    /// The number of line segments that draw each rounded corner.
    open var cornerSegmentCount: Int = 10

    open override var sources: [SCNGeometrySource] {
        unimplemented("SCNPlane.sources (building the vertices of a built-in shape)")
    }

    open override var elements: [SCNGeometryElement] {
        unimplemented("SCNPlane.elements (building the vertices of a built-in shape)")
    }

    override func _vertexBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let half = SIMD3(Float(width) / 2, Float(height) / 2, 0)
        return (-half, half)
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
    open var width: CGFloat = 1
    /// The extent along the Y axis.
    open var height: CGFloat = 1
    /// The extent along the Z axis.
    open var length: CGFloat = 1
    /// The radius of the rounded edges and corners; zero for sharp ones.
    open var chamferRadius: CGFloat = 0
    /// The number of subdivisions of each face along the X axis.
    open var widthSegmentCount: Int = 1
    /// The number of subdivisions of each face along the Y axis.
    open var heightSegmentCount: Int = 1
    /// The number of subdivisions of each face along the Z axis.
    open var lengthSegmentCount: Int = 1
    /// The number of line segments that draw each rounded edge.
    open var chamferSegmentCount: Int = 5

    open override var sources: [SCNGeometrySource] {
        unimplemented("SCNBox.sources (building the vertices of a built-in shape)")
    }

    open override var elements: [SCNGeometryElement] {
        unimplemented("SCNBox.elements (building the vertices of a built-in shape)")
    }

    override func _vertexBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let half = SIMD3(Float(width) / 2, Float(height) / 2, Float(length) / 2)
        return (-half, half)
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

    open var radius: CGFloat = 0.5
    /// Whether the surface is built from triangles of nearly equal size
    /// instead of from lines of latitude and longitude.
    open var isGeodesic: Bool = false
    /// The number of subdivisions around the sphere and from pole to pole.
    open var segmentCount: Int = 48

    open override var sources: [SCNGeometrySource] {
        unimplemented("SCNSphere.sources (building the vertices of a built-in shape)")
    }

    open override var elements: [SCNGeometryElement] {
        unimplemented("SCNSphere.elements (building the vertices of a built-in shape)")
    }

    override func _vertexBounds() -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let half = SIMD3<Float>(repeating: Float(radius))
        return (-half, half)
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
