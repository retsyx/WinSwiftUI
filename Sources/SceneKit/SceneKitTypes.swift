// SceneKit's vector and matrix structures, as they are on macOS: their
// components are CGFloat. Conversions to and from simd types follow Apple's.

// MARK: SCNVector3

/// A three-component vector.
public struct SCNVector3: Sendable {
    public var x: CGFloat
    public var y: CGFloat
    public var z: CGFloat

    public init() { x = 0; y = 0; z = 0 }
    public init(x: CGFloat, y: CGFloat, z: CGFloat) { self.x = x; self.y = y; self.z = z }
}

extension SCNVector3 {
    public init(_ x: Float, _ y: Float, _ z: Float) { self.init(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z)) }
    public init(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) { self.init(x: x, y: y, z: z) }
    public init(_ x: Double, _ y: Double, _ z: Double) { self.init(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z)) }
    public init(_ x: Int, _ y: Int, _ z: Int) { self.init(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z)) }
    public init(_ v: SIMD3<Float>) { self.init(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z)) }
    public init(_ v: SIMD3<Double>) { self.init(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z)) }
}

extension SIMD3 where Scalar == Float {
    public init(_ v: SCNVector3) { self.init(Float(v.x), Float(v.y), Float(v.z)) }
}

extension SIMD3 where Scalar == Double {
    public init(_ v: SCNVector3) { self.init(Double(v.x), Double(v.y), Double(v.z)) }
}

public let SCNVector3Zero = SCNVector3()

public func SCNVector3Make(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SCNVector3 { SCNVector3(x: x, y: y, z: z) }

public func SCNVector3EqualToVector3(_ a: SCNVector3, _ b: SCNVector3) -> Bool {
    a.x == b.x && a.y == b.y && a.z == b.z
}

// MARK: SCNVector4

/// A four-component vector. As a rotation it is an axis in `x`, `y`, `z` and
/// an angle in radians in `w`; as a quaternion, the real part is `w`.
public struct SCNVector4: Sendable {
    public var x: CGFloat
    public var y: CGFloat
    public var z: CGFloat
    public var w: CGFloat

    public init() { x = 0; y = 0; z = 0; w = 0 }
    public init(x: CGFloat, y: CGFloat, z: CGFloat, w: CGFloat) { self.x = x; self.y = y; self.z = z; self.w = w }
}

extension SCNVector4 {
    public init(_ x: Float, _ y: Float, _ z: Float, _ w: Float) {
        self.init(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z), w: CGFloat(w))
    }
    public init(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ w: CGFloat) { self.init(x: x, y: y, z: z, w: w) }
    public init(_ x: Double, _ y: Double, _ z: Double, _ w: Double) {
        self.init(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z), w: CGFloat(w))
    }
    public init(_ x: Int, _ y: Int, _ z: Int, _ w: Int) {
        self.init(x: CGFloat(x), y: CGFloat(y), z: CGFloat(z), w: CGFloat(w))
    }
    public init(_ v: SIMD4<Float>) { self.init(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z), w: CGFloat(v.w)) }
    public init(_ v: SIMD4<Double>) { self.init(x: CGFloat(v.x), y: CGFloat(v.y), z: CGFloat(v.z), w: CGFloat(v.w)) }
}

extension SIMD4 where Scalar == Float {
    public init(_ v: SCNVector4) { self.init(Float(v.x), Float(v.y), Float(v.z), Float(v.w)) }
}

extension SIMD4 where Scalar == Double {
    public init(_ v: SCNVector4) { self.init(Double(v.x), Double(v.y), Double(v.z), Double(v.w)) }
}

/// A quaternion: the imaginary part in `x`, `y`, `z` and the real part in `w`.
public typealias SCNQuaternion = SCNVector4

public let SCNVector4Zero = SCNVector4()

public func SCNVector4Make(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ w: CGFloat) -> SCNVector4 {
    SCNVector4(x: x, y: y, z: z, w: w)
}

public func SCNVector4EqualToVector4(_ a: SCNVector4, _ b: SCNVector4) -> Bool {
    a.x == b.x && a.y == b.y && a.z == b.z && a.w == b.w
}

// MARK: SCNMatrix4

/// A 4×4 matrix. `mRC` is the element in row R and column C, and a point is a
/// row vector multiplied on the left, so a translation is in `m41`, `m42` and
/// `m43`. Each row here is one column of the matching simd matrix.
public struct SCNMatrix4: Sendable {
    public var m11: CGFloat, m12: CGFloat, m13: CGFloat, m14: CGFloat
    public var m21: CGFloat, m22: CGFloat, m23: CGFloat, m24: CGFloat
    public var m31: CGFloat, m32: CGFloat, m33: CGFloat, m34: CGFloat
    public var m41: CGFloat, m42: CGFloat, m43: CGFloat, m44: CGFloat

    /// The zero matrix. Use `SCNMatrix4Identity` for the identity.
    public init() {
        m11 = 0; m12 = 0; m13 = 0; m14 = 0
        m21 = 0; m22 = 0; m23 = 0; m24 = 0
        m31 = 0; m32 = 0; m33 = 0; m34 = 0
        m41 = 0; m42 = 0; m43 = 0; m44 = 0
    }

    public init(m11: CGFloat, m12: CGFloat, m13: CGFloat, m14: CGFloat,
                m21: CGFloat, m22: CGFloat, m23: CGFloat, m24: CGFloat,
                m31: CGFloat, m32: CGFloat, m33: CGFloat, m34: CGFloat,
                m41: CGFloat, m42: CGFloat, m43: CGFloat, m44: CGFloat) {
        self.m11 = m11; self.m12 = m12; self.m13 = m13; self.m14 = m14
        self.m21 = m21; self.m22 = m22; self.m23 = m23; self.m24 = m24
        self.m31 = m31; self.m32 = m32; self.m33 = m33; self.m34 = m34
        self.m41 = m41; self.m42 = m42; self.m43 = m43; self.m44 = m44
    }
}

extension SCNMatrix4 {
    public init(_ m: simd_float4x4) {
        self.init(simd_double4x4(columns: (SIMD4<Double>(m.columns.0), SIMD4<Double>(m.columns.1),
                                           SIMD4<Double>(m.columns.2), SIMD4<Double>(m.columns.3))))
    }

    public init(_ m: simd_double4x4) {
        let c = m.columns
        self.init(m11: CGFloat(c.0.x), m12: CGFloat(c.0.y), m13: CGFloat(c.0.z), m14: CGFloat(c.0.w),
                  m21: CGFloat(c.1.x), m22: CGFloat(c.1.y), m23: CGFloat(c.1.z), m24: CGFloat(c.1.w),
                  m31: CGFloat(c.2.x), m32: CGFloat(c.2.y), m33: CGFloat(c.2.z), m34: CGFloat(c.2.w),
                  m41: CGFloat(c.3.x), m42: CGFloat(c.3.y), m43: CGFloat(c.3.z), m44: CGFloat(c.3.w))
    }
}

extension simd_float4x4 {
    public init(_ m: SCNMatrix4) {
        self.init(columns: (SIMD4(Float(m.m11), Float(m.m12), Float(m.m13), Float(m.m14)),
                            SIMD4(Float(m.m21), Float(m.m22), Float(m.m23), Float(m.m24)),
                            SIMD4(Float(m.m31), Float(m.m32), Float(m.m33), Float(m.m34)),
                            SIMD4(Float(m.m41), Float(m.m42), Float(m.m43), Float(m.m44))))
    }
}

extension simd_double4x4 {
    public init(_ m: SCNMatrix4) {
        self.init(columns: (SIMD4(Double(m.m11), Double(m.m12), Double(m.m13), Double(m.m14)),
                            SIMD4(Double(m.m21), Double(m.m22), Double(m.m23), Double(m.m24)),
                            SIMD4(Double(m.m31), Double(m.m32), Double(m.m33), Double(m.m34)),
                            SIMD4(Double(m.m41), Double(m.m42), Double(m.m43), Double(m.m44))))
    }
}

public let SCNMatrix4Identity = SCNMatrix4(matrix_identity_double4x4)

/// A matrix that moves points by `(tx, ty, tz)`.
public func SCNMatrix4MakeTranslation(_ tx: CGFloat, _ ty: CGFloat, _ tz: CGFloat) -> SCNMatrix4 {
    var matrix = SCNMatrix4Identity
    matrix.m41 = tx; matrix.m42 = ty; matrix.m43 = tz
    return matrix
}

/// A matrix that scales by a factor along each axis.
public func SCNMatrix4MakeScale(_ sx: CGFloat, _ sy: CGFloat, _ sz: CGFloat) -> SCNMatrix4 {
    var matrix = SCNMatrix4Identity
    matrix.m11 = sx; matrix.m22 = sy; matrix.m33 = sz
    return matrix
}

/// A matrix that rotates by `angle` radians about the axis `(x, y, z)`, which
/// need not have length 1. A zero axis gives the identity.
public func SCNMatrix4MakeRotation(_ angle: CGFloat, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SCNMatrix4 {
    let axis = SIMD3<Double>(Double(x), Double(y), Double(z))
    let length = simd_length(axis)
    guard length > 0, length.isFinite else { return SCNMatrix4Identity }
    return SCNMatrix4(simd_double4x4(simd_quatd(angle: Double(angle), axis: axis / length)))
}

/// The product `a × b`: the transformation `a` followed by `b`.
public func SCNMatrix4Mult(_ a: SCNMatrix4, _ b: SCNMatrix4) -> SCNMatrix4 {
    SCNMatrix4(simd_double4x4(b) * simd_double4x4(a))
}

/// The inverse of a matrix. The result for a singular matrix is not meaningful.
public func SCNMatrix4Invert(_ m: SCNMatrix4) -> SCNMatrix4 {
    SCNMatrix4(simd_double4x4(m).inverse)
}

public func SCNMatrix4IsIdentity(_ m: SCNMatrix4) -> Bool {
    simd_double4x4(m) == matrix_identity_double4x4
}

public func SCNMatrix4EqualToMatrix4(_ a: SCNMatrix4, _ b: SCNMatrix4) -> Bool {
    simd_double4x4(a) == simd_double4x4(b)
}

// MARK: NSValue

extension NSValue {
    // Windows Foundation cannot box a structure by its Objective-C type
    // encoding, so these values are boxed as arrays of Double, which have the
    // same bytes. `objCType` therefore reads "[3d]", "[4d]" or "[16d]".
    private static let vector3Encoding = "[3d]"
    private static let vector4Encoding = "[4d]"
    private static let matrix4Encoding = "[16d]"

    public convenience init(scnVector3 v: SCNVector3) {
        var value = v
        self.init(bytes: &value, objCType: NSValue.vector3Encoding)
    }

    public convenience init(scnVector4 v: SCNVector4) {
        var value = v
        self.init(bytes: &value, objCType: NSValue.vector4Encoding)
    }

    public convenience init(scnMatrix4 v: SCNMatrix4) {
        var value = v
        self.init(bytes: &value, objCType: NSValue.matrix4Encoding)
    }

    /// The boxed vector, or zero when the value holds something else.
    public var scnVector3Value: SCNVector3 {
        var value = SCNVector3()
        if String(cString: objCType) == NSValue.vector3Encoding { getValue(&value) }
        return value
    }

    /// The boxed vector, or zero when the value holds something else.
    public var scnVector4Value: SCNVector4 {
        var value = SCNVector4()
        if String(cString: objCType) == NSValue.vector4Encoding { getValue(&value) }
        return value
    }

    /// The boxed matrix, or zero when the value holds something else.
    public var scnMatrix4Value: SCNMatrix4 {
        var value = SCNMatrix4()
        if String(cString: objCType) == NSValue.matrix4Encoding { getValue(&value) }
        return value
    }
}
