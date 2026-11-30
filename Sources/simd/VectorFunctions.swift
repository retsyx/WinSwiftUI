// Vector functions of Apple's simd module.
//
// Apple declares each of these once per concrete vector type. Here each is
// one generic function over the standard library's `SIMD` protocol, which
// accepts the same calls and keeps overload sets small. They are transparent,
// so a call with a concrete vector type compiles to the specialised code.

// MARK: Elementwise functions

/// The elementwise absolute value of a vector.
@_transparent
public func simd_abs<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint {
    var result = x
    for index in result.indices { result[index] = x[index].magnitude }
    return result
}

/// The elementwise absolute value of a vector. The most negative value has no
/// positive counterpart and is returned unchanged, as in C.
@_transparent
public func simd_abs<V: SIMD>(_ x: V) -> V where V.Scalar: FixedWidthInteger & SignedInteger {
    x.replacing(with: 0 &- x, where: x .< 0)
}

/// The elementwise minimum of two vectors.
@_transparent
public func simd_min<V: SIMD>(_ x: V, _ y: V) -> V where V.Scalar: Comparable {
    pointwiseMin(x, y)
}

/// The elementwise maximum of two vectors.
@_transparent
public func simd_max<V: SIMD>(_ x: V, _ y: V) -> V where V.Scalar: Comparable {
    pointwiseMax(x, y)
}

/// Each element of `x` limited to the range `min...max`, elementwise.
@_transparent
public func simd_clamp<V: SIMD>(_ x: V, _ min: V, _ max: V) -> V where V.Scalar: Comparable {
    pointwiseMin(pointwiseMax(x, min), max)
}

/// Each element of `x` limited to the range `min...max`.
@_transparent
public func simd_clamp<V: SIMD>(_ x: V, _ min: V.Scalar, _ max: V.Scalar) -> V where V.Scalar: Comparable {
    pointwiseMin(pointwiseMax(x, V(repeating: min)), V(repeating: max))
}

/// -1, 0 or +1 for each element, by its sign. Zero and NaN give 0.
@_transparent
public func simd_sign<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint {
    var result = V()
    for index in result.indices {
        let value = x[index]
        result[index] = value > 0 ? 1 : value < 0 ? -1 : 0
    }
    return result
}

/// The linear interpolation `x + t * (y - x)`, elementwise.
@_transparent
public func simd_mix<V: SIMD>(_ x: V, _ y: V, _ t: V) -> V where V.Scalar: FloatingPoint {
    x + t * (y - x)
}

/// The linear interpolation `x + t * (y - x)`.
@_transparent
public func simd_mix<V: SIMD>(_ x: V, _ y: V, _ t: V.Scalar) -> V where V.Scalar: FloatingPoint {
    x + (y - x) * t
}

/// The elementwise reciprocal.
@_transparent
public func simd_recip<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint {
    V(repeating: 1) / x
}

/// The elementwise reciprocal square root.
@_transparent
public func simd_rsqrt<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint {
    V(repeating: 1) / x.squareRoot()
}

/// The fractional part of each element, in `0..<1`.
@_transparent
public func simd_fract<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint {
    pointwiseMin(x - x.rounded(.down), V(repeating: V.Scalar(1).nextDown))
}

/// 0 where `x < edge` and 1 elsewhere, elementwise.
@_transparent
public func simd_step<V: SIMD>(_ edge: V, _ x: V) -> V where V.Scalar: FloatingPoint {
    V(repeating: 1).replacing(with: 0, where: x .< edge)
}

/// Hermite interpolation between 0 at `edge0` and 1 at `edge1`, elementwise.
@_transparent
public func simd_smoothstep<V: SIMD>(_ edge0: V, _ edge1: V, _ x: V) -> V where V.Scalar: FloatingPoint {
    let t = simd_clamp((x - edge0) / (edge1 - edge0), 0, 1)
    return t * t * (V(repeating: 3) - t * 2)
}

// MARK: Reductions

/// The sum of the elements.
@_transparent
public func simd_reduce_add<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint {
    x.sum()
}

/// The sum of the elements, wrapping on overflow.
@_transparent
public func simd_reduce_add<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FixedWidthInteger {
    x.wrappedSum()
}

/// The smallest element.
@_transparent
public func simd_reduce_min<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: Comparable {
    x.min()
}

/// The largest element.
@_transparent
public func simd_reduce_max<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: Comparable {
    x.max()
}

/// True when every element of `x` equals the matching element of `y`.
@_transparent
public func simd_equal<V: SIMD>(_ x: V, _ y: V) -> Bool {
    x == y
}

// MARK: Geometry

/// The dot product of two vectors.
@_transparent
public func simd_dot<V: SIMD>(_ x: V, _ y: V) -> V.Scalar where V.Scalar: FloatingPoint {
    (x * y).sum()
}

/// The projection of `x` onto `y`.
@_transparent
public func simd_project<V: SIMD>(_ x: V, _ y: V) -> V where V.Scalar: FloatingPoint {
    y * (simd_dot(x, y) / simd_dot(y, y))
}

/// The squared Euclidean length of a vector.
@_transparent
public func simd_length_squared<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint {
    (x * x).sum()
}

/// The Euclidean length of a vector.
@_transparent
public func simd_length<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint {
    (x * x).sum().squareRoot()
}

/// The sum of the absolute values of the elements.
@_transparent
public func simd_norm_one<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint {
    simd_abs(x).sum()
}

/// The largest absolute value among the elements.
@_transparent
public func simd_norm_inf<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint {
    simd_abs(x).max()
}

/// The squared Euclidean distance between two points.
@_transparent
public func simd_distance_squared<V: SIMD>(_ x: V, _ y: V) -> V.Scalar where V.Scalar: FloatingPoint {
    simd_length_squared(x - y)
}

/// The Euclidean distance between two points.
@_transparent
public func simd_distance<V: SIMD>(_ x: V, _ y: V) -> V.Scalar where V.Scalar: FloatingPoint {
    simd_length(x - y)
}

/// A vector of length 1 pointing the same way as `x`. The result for a zero
/// vector is not a number.
@_transparent
public func simd_normalize<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint {
    x / simd_length(x)
}

/// The cross product of two three-dimensional vectors.
@_transparent
public func simd_cross<Scalar: SIMDScalar & FloatingPoint>(_ x: SIMD3<Scalar>, _ y: SIMD3<Scalar>) -> SIMD3<Scalar> {
    SIMD3(x.y * y.z - x.z * y.y, x.z * y.x - x.x * y.z, x.x * y.y - x.y * y.x)
}

/// The cross product of two two-dimensional vectors, treated as lying in the
/// XY plane. The result points along Z.
@_transparent
public func simd_cross<Scalar: SIMDScalar & FloatingPoint>(_ x: SIMD2<Scalar>, _ y: SIMD2<Scalar>) -> SIMD3<Scalar> {
    SIMD3(0, 0, x.x * y.y - x.y * y.x)
}

/// `x` reflected through the plane whose unit normal is `n`.
@_transparent
public func simd_reflect<V: SIMD>(_ x: V, _ n: V) -> V where V.Scalar: FloatingPoint {
    x - n * (2 * simd_dot(x, n))
}

/// The refraction of the unit incident vector `x` at a surface with unit
/// normal `n` and ratio of refraction indices `eta`. Zero on total internal
/// reflection.
@_transparent
public func simd_refract<V: SIMD>(_ x: V, _ n: V, _ eta: V.Scalar) -> V where V.Scalar: FloatingPoint {
    let cosine = simd_dot(x, n)
    let k = 1 - eta * eta * (1 - cosine * cosine)
    return k >= 0 ? x * eta - n * (eta * cosine + k.squareRoot()) : V()
}

// MARK: Unprefixed forms

/// The elementwise absolute value of a vector.
@_transparent
public func abs<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { simd_abs(x) }

/// The elementwise absolute value of a vector.
@_transparent
public func abs<V: SIMD>(_ x: V) -> V where V.Scalar: FixedWidthInteger & SignedInteger { simd_abs(x) }

/// The elementwise minimum of two vectors.
@_transparent
public func min<V: SIMD>(_ x: V, _ y: V) -> V where V.Scalar: Comparable { pointwiseMin(x, y) }

/// The elementwise minimum of a vector and a scalar.
@_transparent
public func min<V: SIMD>(_ x: V, _ y: V.Scalar) -> V where V.Scalar: Comparable {
    pointwiseMin(x, V(repeating: y))
}

/// The elementwise maximum of two vectors.
@_transparent
public func max<V: SIMD>(_ x: V, _ y: V) -> V where V.Scalar: Comparable { pointwiseMax(x, y) }

/// The elementwise maximum of a vector and a scalar.
@_transparent
public func max<V: SIMD>(_ x: V, _ y: V.Scalar) -> V where V.Scalar: Comparable {
    pointwiseMax(x, V(repeating: y))
}

/// Each element of `x` limited to the range `min...max`, elementwise.
@_transparent
public func clamp<V: SIMD>(_ x: V, min: V, max: V) -> V where V.Scalar: Comparable {
    simd_clamp(x, min, max)
}

/// Each element of `x` limited to the range `min...max`.
@_transparent
public func clamp<V: SIMD>(_ x: V, min: V.Scalar, max: V.Scalar) -> V where V.Scalar: Comparable {
    simd_clamp(x, min, max)
}

/// -1, 0 or +1 for each element, by its sign.
@_transparent
public func sign<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { simd_sign(x) }

/// The linear interpolation `x + t * (y - x)`, elementwise.
@_transparent
public func mix<V: SIMD>(_ x: V, _ y: V, t: V) -> V where V.Scalar: FloatingPoint { simd_mix(x, y, t) }

/// The linear interpolation `x + t * (y - x)`.
@_transparent
public func mix<V: SIMD>(_ x: V, _ y: V, t: V.Scalar) -> V where V.Scalar: FloatingPoint { simd_mix(x, y, t) }

/// The elementwise reciprocal.
@_transparent
public func recip<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { simd_recip(x) }

/// The elementwise reciprocal square root.
@_transparent
public func rsqrt<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { simd_rsqrt(x) }

/// The fractional part of each element, in `0..<1`.
@_transparent
public func fract<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { simd_fract(x) }

/// 0 where `x < edge` and 1 elsewhere, elementwise.
@_transparent
public func step<V: SIMD>(_ x: V, edge: V) -> V where V.Scalar: FloatingPoint { simd_step(edge, x) }

/// Hermite interpolation between 0 at `edge0` and 1 at `edge1`, elementwise.
@_transparent
public func smoothstep<V: SIMD>(_ x: V, edge0: V, edge1: V) -> V where V.Scalar: FloatingPoint {
    simd_smoothstep(edge0, edge1, x)
}

/// Each element rounded toward positive infinity.
@_transparent
public func ceil<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { x.rounded(.up) }

/// Each element rounded toward negative infinity.
@_transparent
public func floor<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { x.rounded(.down) }

/// Each element rounded toward zero.
@_transparent
public func trunc<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { x.rounded(.towardZero) }

/// The sum of the elements.
@_transparent
public func reduce_add<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint { x.sum() }

/// The sum of the elements, wrapping on overflow.
@_transparent
public func reduce_add<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FixedWidthInteger { x.wrappedSum() }

/// The smallest element.
@_transparent
public func reduce_min<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: Comparable { x.min() }

/// The largest element.
@_transparent
public func reduce_max<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: Comparable { x.max() }

/// The dot product of two vectors.
@_transparent
public func dot<V: SIMD>(_ x: V, _ y: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_dot(x, y) }

/// The projection of `x` onto `y`.
@_transparent
public func project<V: SIMD>(_ x: V, _ y: V) -> V where V.Scalar: FloatingPoint { simd_project(x, y) }

/// The squared Euclidean length of a vector.
@_transparent
public func length_squared<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length_squared(x) }

/// The Euclidean length of a vector.
@_transparent
public func length<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_length(x) }

/// The sum of the absolute values of the elements.
@_transparent
public func norm_one<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_norm_one(x) }

/// The largest absolute value among the elements.
@_transparent
public func norm_inf<V: SIMD>(_ x: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_norm_inf(x) }

/// The squared Euclidean distance between two points.
@_transparent
public func distance_squared<V: SIMD>(_ x: V, _ y: V) -> V.Scalar where V.Scalar: FloatingPoint {
    simd_distance_squared(x, y)
}

/// The Euclidean distance between two points.
@_transparent
public func distance<V: SIMD>(_ x: V, _ y: V) -> V.Scalar where V.Scalar: FloatingPoint { simd_distance(x, y) }

/// A vector of length 1 pointing the same way as `x`.
@_transparent
public func normalize<V: SIMD>(_ x: V) -> V where V.Scalar: FloatingPoint { simd_normalize(x) }

/// The cross product of two three-dimensional vectors.
@_transparent
public func cross<Scalar: SIMDScalar & FloatingPoint>(_ x: SIMD3<Scalar>, _ y: SIMD3<Scalar>) -> SIMD3<Scalar> {
    simd_cross(x, y)
}

/// The cross product of two two-dimensional vectors; the result points along Z.
@_transparent
public func cross<Scalar: SIMDScalar & FloatingPoint>(_ x: SIMD2<Scalar>, _ y: SIMD2<Scalar>) -> SIMD3<Scalar> {
    simd_cross(x, y)
}

/// `x` reflected through the plane whose unit normal is `n`.
@_transparent
public func reflect<V: SIMD>(_ x: V, n: V) -> V where V.Scalar: FloatingPoint { simd_reflect(x, n) }

/// The refraction of the unit incident vector `x` at a surface with unit
/// normal `n` and ratio of refraction indices `eta`.
@_transparent
public func refract<V: SIMD>(_ x: V, n: V, eta: V.Scalar) -> V where V.Scalar: FloatingPoint {
    simd_refract(x, n, eta)
}
