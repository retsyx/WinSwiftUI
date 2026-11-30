// WSUsimd: stands in for Apple's simd module.
//
// Pure Swift on top of the standard library's SIMD types. Vectors are the
// standard library's `SIMD2`, `SIMD3` and `SIMD4`, exactly as on Apple
// platforms, so their layout is the standard library's: `SIMD3<Float>` has a
// stride of 16. Matrices are column-major structs of those vectors, so a
// `simd_float4x4` has a stride of 64 and can be copied into a GPU buffer.
// Owner: work package 1.5B.
//
// Files:
//   simd.swift              type aliases
//   VectorFunctions.swift   simd_dot, simd_cross, ... and the unprefixed forms
//   FloatMatrices.swift     simd_float2x2, simd_float3x3, simd_float4x4
//   FloatQuaternion.swift   simd_quatf
//   DoubleMatrices.swift    generated from FloatMatrices.swift, see its header
//   DoubleQuaternion.swift  generated from FloatQuaternion.swift

// MARK: Vector type aliases

public typealias simd_float2 = SIMD2<Float>
public typealias simd_float3 = SIMD3<Float>
public typealias simd_float4 = SIMD4<Float>
public typealias simd_float8 = SIMD8<Float>
public typealias simd_float16 = SIMD16<Float>

public typealias simd_double2 = SIMD2<Double>
public typealias simd_double3 = SIMD3<Double>
public typealias simd_double4 = SIMD4<Double>
public typealias simd_double8 = SIMD8<Double>

public typealias simd_int2 = SIMD2<Int32>
public typealias simd_int3 = SIMD3<Int32>
public typealias simd_int4 = SIMD4<Int32>
public typealias simd_int8 = SIMD8<Int32>
public typealias simd_int16 = SIMD16<Int32>

public typealias simd_uint2 = SIMD2<UInt32>
public typealias simd_uint3 = SIMD3<UInt32>
public typealias simd_uint4 = SIMD4<UInt32>
public typealias simd_uint8 = SIMD8<UInt32>
public typealias simd_uint16 = SIMD16<UInt32>

public typealias vector_float2 = simd_float2
public typealias vector_float3 = simd_float3
public typealias vector_float4 = simd_float4
public typealias vector_double2 = simd_double2
public typealias vector_double3 = simd_double3
public typealias vector_double4 = simd_double4
public typealias vector_int2 = simd_int2
public typealias vector_int3 = simd_int3
public typealias vector_int4 = simd_int4
public typealias vector_uint2 = simd_uint2
public typealias vector_uint3 = simd_uint3
public typealias vector_uint4 = simd_uint4

// MARK: Matrix and quaternion type aliases

public typealias matrix_float2x2 = simd_float2x2
public typealias matrix_float3x3 = simd_float3x3
public typealias matrix_float4x4 = simd_float4x4
public typealias matrix_double2x2 = simd_double2x2
public typealias matrix_double3x3 = simd_double3x3
public typealias matrix_double4x4 = simd_double4x4

public typealias float2x2 = simd_float2x2
public typealias float3x3 = simd_float3x3
public typealias float4x4 = simd_float4x4
public typealias double2x2 = simd_double2x2
public typealias double3x3 = simd_double3x3
public typealias double4x4 = simd_double4x4
