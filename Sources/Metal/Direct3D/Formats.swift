// Metal's formats and state enumerations in Direct3D 11's terms.

import WinSDK
import WinSDK.DirectX.Direct3D11

/// How a Metal pixel format is stored and viewed in Direct3D 11.
struct PixelFormatInfo {
    /// The format of colour views (render target and shader resource).
    var view: DXGI_FORMAT
    /// The format the texture resource is made with: the typeless family when
    /// views of another format in the family may be made, else `view`.
    var resource: DXGI_FORMAT
    /// For depth formats, the depth-stencil view's format.
    var depthStencilView: DXGI_FORMAT?
    var bytesPerPixel: Int
    var isDepth: Bool { depthStencilView != nil }
    var hasStencil = false
    /// Whether the format can be a render target.
    var renderable = true

    /// The table: what LAD uses, and the formats whose Direct3D counterpart
    /// is exact. Any other format traps by name.
    static func of(_ format: MTLPixelFormat) -> PixelFormatInfo {
        guard let info = table(format) else {
            unimplemented(case: "MTLPixelFormat.\(format) on Direct3D 11")
        }
        return info
    }

    static func isSupported(_ format: MTLPixelFormat) -> Bool { table(format) != nil }

    private static func color(_ view: DXGI_FORMAT, _ family: DXGI_FORMAT?, _ bytes: Int,
                              renderable: Bool = true) -> PixelFormatInfo {
        PixelFormatInfo(view: view, resource: family ?? view, depthStencilView: nil, bytesPerPixel: bytes,
                        renderable: renderable)
    }

    private static func depth(_ resource: DXGI_FORMAT, depth: DXGI_FORMAT, shader: DXGI_FORMAT, _ bytes: Int,
                              stencil: Bool) -> PixelFormatInfo {
        PixelFormatInfo(view: shader, resource: resource, depthStencilView: depth, bytesPerPixel: bytes, hasStencil: stencil)
    }

    private static func table(_ format: MTLPixelFormat) -> PixelFormatInfo? {
        switch format {
        case .a8Unorm: return color(DXGI_FORMAT_A8_UNORM, nil, 1)
        case .r8Unorm: return color(DXGI_FORMAT_R8_UNORM, DXGI_FORMAT_R8_TYPELESS, 1)
        case .r8Snorm: return color(DXGI_FORMAT_R8_SNORM, DXGI_FORMAT_R8_TYPELESS, 1)
        case .r8Uint: return color(DXGI_FORMAT_R8_UINT, DXGI_FORMAT_R8_TYPELESS, 1)
        case .r8Sint: return color(DXGI_FORMAT_R8_SINT, DXGI_FORMAT_R8_TYPELESS, 1)
        case .r16Unorm: return color(DXGI_FORMAT_R16_UNORM, DXGI_FORMAT_R16_TYPELESS, 2)
        case .r16Snorm: return color(DXGI_FORMAT_R16_SNORM, DXGI_FORMAT_R16_TYPELESS, 2)
        case .r16Uint: return color(DXGI_FORMAT_R16_UINT, DXGI_FORMAT_R16_TYPELESS, 2)
        case .r16Sint: return color(DXGI_FORMAT_R16_SINT, DXGI_FORMAT_R16_TYPELESS, 2)
        case .r16Float: return color(DXGI_FORMAT_R16_FLOAT, DXGI_FORMAT_R16_TYPELESS, 2)
        case .rg8Unorm: return color(DXGI_FORMAT_R8G8_UNORM, DXGI_FORMAT_R8G8_TYPELESS, 2)
        case .rg8Snorm: return color(DXGI_FORMAT_R8G8_SNORM, DXGI_FORMAT_R8G8_TYPELESS, 2)
        case .rg8Uint: return color(DXGI_FORMAT_R8G8_UINT, DXGI_FORMAT_R8G8_TYPELESS, 2)
        case .rg8Sint: return color(DXGI_FORMAT_R8G8_SINT, DXGI_FORMAT_R8G8_TYPELESS, 2)
        case .r32Uint: return color(DXGI_FORMAT_R32_UINT, DXGI_FORMAT_R32_TYPELESS, 4)
        case .r32Sint: return color(DXGI_FORMAT_R32_SINT, DXGI_FORMAT_R32_TYPELESS, 4)
        case .r32Float: return color(DXGI_FORMAT_R32_FLOAT, DXGI_FORMAT_R32_TYPELESS, 4)
        case .rg16Unorm: return color(DXGI_FORMAT_R16G16_UNORM, DXGI_FORMAT_R16G16_TYPELESS, 4)
        case .rg16Snorm: return color(DXGI_FORMAT_R16G16_SNORM, DXGI_FORMAT_R16G16_TYPELESS, 4)
        case .rg16Uint: return color(DXGI_FORMAT_R16G16_UINT, DXGI_FORMAT_R16G16_TYPELESS, 4)
        case .rg16Sint: return color(DXGI_FORMAT_R16G16_SINT, DXGI_FORMAT_R16G16_TYPELESS, 4)
        case .rg16Float: return color(DXGI_FORMAT_R16G16_FLOAT, DXGI_FORMAT_R16G16_TYPELESS, 4)
        case .rgba8Unorm: return color(DXGI_FORMAT_R8G8B8A8_UNORM, DXGI_FORMAT_R8G8B8A8_TYPELESS, 4)
        case .rgba8Unorm_srgb: return color(DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, DXGI_FORMAT_R8G8B8A8_TYPELESS, 4)
        case .rgba8Snorm: return color(DXGI_FORMAT_R8G8B8A8_SNORM, DXGI_FORMAT_R8G8B8A8_TYPELESS, 4)
        case .rgba8Uint: return color(DXGI_FORMAT_R8G8B8A8_UINT, DXGI_FORMAT_R8G8B8A8_TYPELESS, 4)
        case .rgba8Sint: return color(DXGI_FORMAT_R8G8B8A8_SINT, DXGI_FORMAT_R8G8B8A8_TYPELESS, 4)
        case .bgra8Unorm: return color(DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_FORMAT_B8G8R8A8_TYPELESS, 4)
        case .bgra8Unorm_srgb: return color(DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, DXGI_FORMAT_B8G8R8A8_TYPELESS, 4)
        case .rgb10a2Unorm: return color(DXGI_FORMAT_R10G10B10A2_UNORM, DXGI_FORMAT_R10G10B10A2_TYPELESS, 4)
        case .rgb10a2Uint: return color(DXGI_FORMAT_R10G10B10A2_UINT, DXGI_FORMAT_R10G10B10A2_TYPELESS, 4)
        case .rg11b10Float: return color(DXGI_FORMAT_R11G11B10_FLOAT, nil, 4)
        case .rgb9e5Float: return color(DXGI_FORMAT_R9G9B9E5_SHAREDEXP, nil, 4, renderable: false)
        case .rg32Uint: return color(DXGI_FORMAT_R32G32_UINT, DXGI_FORMAT_R32G32_TYPELESS, 8)
        case .rg32Sint: return color(DXGI_FORMAT_R32G32_SINT, DXGI_FORMAT_R32G32_TYPELESS, 8)
        case .rg32Float: return color(DXGI_FORMAT_R32G32_FLOAT, DXGI_FORMAT_R32G32_TYPELESS, 8)
        case .rgba16Unorm: return color(DXGI_FORMAT_R16G16B16A16_UNORM, DXGI_FORMAT_R16G16B16A16_TYPELESS, 8)
        case .rgba16Snorm: return color(DXGI_FORMAT_R16G16B16A16_SNORM, DXGI_FORMAT_R16G16B16A16_TYPELESS, 8)
        case .rgba16Uint: return color(DXGI_FORMAT_R16G16B16A16_UINT, DXGI_FORMAT_R16G16B16A16_TYPELESS, 8)
        case .rgba16Sint: return color(DXGI_FORMAT_R16G16B16A16_SINT, DXGI_FORMAT_R16G16B16A16_TYPELESS, 8)
        case .rgba16Float: return color(DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_R16G16B16A16_TYPELESS, 8)
        case .rgba32Uint: return color(DXGI_FORMAT_R32G32B32A32_UINT, DXGI_FORMAT_R32G32B32A32_TYPELESS, 16)
        case .rgba32Sint: return color(DXGI_FORMAT_R32G32B32A32_SINT, DXGI_FORMAT_R32G32B32A32_TYPELESS, 16)
        case .rgba32Float: return color(DXGI_FORMAT_R32G32B32A32_FLOAT, DXGI_FORMAT_R32G32B32A32_TYPELESS, 16)
        case .depth16Unorm:
            return depth(DXGI_FORMAT_R16_TYPELESS, depth: DXGI_FORMAT_D16_UNORM, shader: DXGI_FORMAT_R16_UNORM, 2, stencil: false)
        case .depth32Float:
            return depth(DXGI_FORMAT_R32_TYPELESS, depth: DXGI_FORMAT_D32_FLOAT, shader: DXGI_FORMAT_R32_FLOAT, 4, stencil: false)
        case .depth24Unorm_stencil8:
            return depth(DXGI_FORMAT_R24G8_TYPELESS, depth: DXGI_FORMAT_D24_UNORM_S8_UINT,
                         shader: DXGI_FORMAT_R24_UNORM_X8_TYPELESS, 4, stencil: true)
        case .depth32Float_stencil8:
            return depth(DXGI_FORMAT_R32G8X24_TYPELESS, depth: DXGI_FORMAT_D32_FLOAT_S8X24_UINT,
                         shader: DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS, 8, stencil: true)
        default:
            // r8Unorm_srgb, rg8Unorm_srgb, the packed 16-bit formats,
            // bgr10a2Unorm, stencil8 and the stencil views have no exact
            // Direct3D 11 counterpart.
            return nil
        }
    }
}

extension MTLVertexFormat {
    /// The input-layout format of a vertex attribute.
    var dxgi: DXGI_FORMAT {
        switch self {
        case .float: return DXGI_FORMAT_R32_FLOAT
        case .float2: return DXGI_FORMAT_R32G32_FLOAT
        case .float3: return DXGI_FORMAT_R32G32B32_FLOAT
        case .float4: return DXGI_FORMAT_R32G32B32A32_FLOAT
        case .int: return DXGI_FORMAT_R32_SINT
        case .int2: return DXGI_FORMAT_R32G32_SINT
        case .int3: return DXGI_FORMAT_R32G32B32_SINT
        case .int4: return DXGI_FORMAT_R32G32B32A32_SINT
        case .uint: return DXGI_FORMAT_R32_UINT
        case .uint2: return DXGI_FORMAT_R32G32_UINT
        case .uint3: return DXGI_FORMAT_R32G32B32_UINT
        case .uint4: return DXGI_FORMAT_R32G32B32A32_UINT
        case .half: return DXGI_FORMAT_R16_FLOAT
        case .half2: return DXGI_FORMAT_R16G16_FLOAT
        case .half4: return DXGI_FORMAT_R16G16B16A16_FLOAT
        case .uchar: return DXGI_FORMAT_R8_UINT
        case .uchar2: return DXGI_FORMAT_R8G8_UINT
        case .uchar4: return DXGI_FORMAT_R8G8B8A8_UINT
        case .char: return DXGI_FORMAT_R8_SINT
        case .char2: return DXGI_FORMAT_R8G8_SINT
        case .char4: return DXGI_FORMAT_R8G8B8A8_SINT
        case .ucharNormalized: return DXGI_FORMAT_R8_UNORM
        case .uchar2Normalized: return DXGI_FORMAT_R8G8_UNORM
        case .uchar4Normalized: return DXGI_FORMAT_R8G8B8A8_UNORM
        case .charNormalized: return DXGI_FORMAT_R8_SNORM
        case .char2Normalized: return DXGI_FORMAT_R8G8_SNORM
        case .char4Normalized: return DXGI_FORMAT_R8G8B8A8_SNORM
        case .ushort: return DXGI_FORMAT_R16_UINT
        case .ushort2: return DXGI_FORMAT_R16G16_UINT
        case .ushort4: return DXGI_FORMAT_R16G16B16A16_UINT
        case .short: return DXGI_FORMAT_R16_SINT
        case .short2: return DXGI_FORMAT_R16G16_SINT
        case .short4: return DXGI_FORMAT_R16G16B16A16_SINT
        case .ushortNormalized: return DXGI_FORMAT_R16_UNORM
        case .ushort2Normalized: return DXGI_FORMAT_R16G16_UNORM
        case .ushort4Normalized: return DXGI_FORMAT_R16G16B16A16_UNORM
        case .shortNormalized: return DXGI_FORMAT_R16_SNORM
        case .short2Normalized: return DXGI_FORMAT_R16G16_SNORM
        case .short4Normalized: return DXGI_FORMAT_R16G16B16A16_SNORM
        case .uint1010102Normalized: return DXGI_FORMAT_R10G10B10A2_UNORM
        case .uchar4Normalized_bgra: return DXGI_FORMAT_B8G8R8A8_UNORM
        default:
            // The three-component 8- and 16-bit formats and the signed
            // 10-10-10-2 format have no Direct3D 11 vertex format.
            unimplemented(case: "MTLVertexFormat.\(self) on Direct3D 11")
        }
    }
}

extension MTLCompareFunction {
    var d3d: D3D11_COMPARISON_FUNC {
        switch self {
        case .never: return D3D11_COMPARISON_NEVER
        case .less: return D3D11_COMPARISON_LESS
        case .equal: return D3D11_COMPARISON_EQUAL
        case .lessEqual: return D3D11_COMPARISON_LESS_EQUAL
        case .greater: return D3D11_COMPARISON_GREATER
        case .notEqual: return D3D11_COMPARISON_NOT_EQUAL
        case .greaterEqual: return D3D11_COMPARISON_GREATER_EQUAL
        case .always: return D3D11_COMPARISON_ALWAYS
        }
    }
}

extension MTLStencilOperation {
    var d3d: D3D11_STENCIL_OP {
        switch self {
        case .keep: return D3D11_STENCIL_OP_KEEP
        case .zero: return D3D11_STENCIL_OP_ZERO
        case .replace: return D3D11_STENCIL_OP_REPLACE
        case .incrementClamp: return D3D11_STENCIL_OP_INCR_SAT
        case .decrementClamp: return D3D11_STENCIL_OP_DECR_SAT
        case .invert: return D3D11_STENCIL_OP_INVERT
        case .incrementWrap: return D3D11_STENCIL_OP_INCR
        case .decrementWrap: return D3D11_STENCIL_OP_DECR
        }
    }
}

extension MTLBlendOperation {
    var d3d: D3D11_BLEND_OP {
        switch self {
        case .add: return D3D11_BLEND_OP_ADD
        case .subtract: return D3D11_BLEND_OP_SUBTRACT
        case .reverseSubtract: return D3D11_BLEND_OP_REV_SUBTRACT
        case .min: return D3D11_BLEND_OP_MIN
        case .max: return D3D11_BLEND_OP_MAX
        }
    }
}

extension MTLBlendFactor {
    /// The factor for the colour channels. Direct3D 11's blend factor is one
    /// colour; Metal's `blendAlpha` would need its alpha in every channel.
    var d3dColor: D3D11_BLEND {
        switch self {
        case .blendAlpha, .oneMinusBlendAlpha:
            unimplemented(case: "MTLBlendFactor.\(self) for colour channels on Direct3D 11")
        case .sourceColor: return D3D11_BLEND_SRC_COLOR
        case .oneMinusSourceColor: return D3D11_BLEND_INV_SRC_COLOR
        case .destinationColor: return D3D11_BLEND_DEST_COLOR
        case .oneMinusDestinationColor: return D3D11_BLEND_INV_DEST_COLOR
        case .source1Color: return D3D11_BLEND_SRC1_COLOR
        case .oneMinusSource1Color: return D3D11_BLEND_INV_SRC1_COLOR
        default:
            return d3dAlpha
        }
    }

    /// The factor for the alpha channel. Direct3D refuses the colour factors
    /// there; for the alpha channel they mean the alpha factors.
    var d3dAlpha: D3D11_BLEND {
        switch self {
        case .zero: return D3D11_BLEND_ZERO
        case .one: return D3D11_BLEND_ONE
        case .sourceColor: return D3D11_BLEND_SRC_ALPHA
        case .oneMinusSourceColor: return D3D11_BLEND_INV_SRC_ALPHA
        case .sourceAlpha: return D3D11_BLEND_SRC_ALPHA
        case .oneMinusSourceAlpha: return D3D11_BLEND_INV_SRC_ALPHA
        case .destinationColor: return D3D11_BLEND_DEST_ALPHA
        case .oneMinusDestinationColor: return D3D11_BLEND_INV_DEST_ALPHA
        case .destinationAlpha: return D3D11_BLEND_DEST_ALPHA
        case .oneMinusDestinationAlpha: return D3D11_BLEND_INV_DEST_ALPHA
        case .sourceAlphaSaturated: return D3D11_BLEND_SRC_ALPHA_SAT
        case .blendColor, .blendAlpha: return D3D11_BLEND_BLEND_FACTOR
        case .oneMinusBlendColor, .oneMinusBlendAlpha: return D3D11_BLEND_INV_BLEND_FACTOR
        case .source1Color: return D3D11_BLEND_SRC1_ALPHA
        case .oneMinusSource1Color: return D3D11_BLEND_INV_SRC1_ALPHA
        case .source1Alpha: return D3D11_BLEND_SRC1_ALPHA
        case .oneMinusSource1Alpha: return D3D11_BLEND_INV_SRC1_ALPHA
        }
    }
}

extension MTLColorWriteMask {
    /// Metal puts red in the highest bit, Direct3D in the lowest.
    var d3d: UINT8 {
        var mask: UINT8 = 0
        if contains(.red) { mask |= UINT8(D3D11_COLOR_WRITE_ENABLE_RED.rawValue) }
        if contains(.green) { mask |= UINT8(D3D11_COLOR_WRITE_ENABLE_GREEN.rawValue) }
        if contains(.blue) { mask |= UINT8(D3D11_COLOR_WRITE_ENABLE_BLUE.rawValue) }
        if contains(.alpha) { mask |= UINT8(D3D11_COLOR_WRITE_ENABLE_ALPHA.rawValue) }
        return mask
    }
}

extension MTLPrimitiveType {
    var d3d: D3D11_PRIMITIVE_TOPOLOGY {
        switch self {
        case .point: return D3D11_PRIMITIVE_TOPOLOGY_POINTLIST
        case .line: return D3D11_PRIMITIVE_TOPOLOGY_LINELIST
        case .lineStrip: return D3D11_PRIMITIVE_TOPOLOGY_LINESTRIP
        case .triangle: return D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST
        case .triangleStrip: return D3D11_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP
        }
    }
}

extension MTLSamplerAddressMode {
    var d3d: D3D11_TEXTURE_ADDRESS_MODE {
        switch self {
        case .clampToEdge: return D3D11_TEXTURE_ADDRESS_CLAMP
        case .mirrorClampToEdge: return D3D11_TEXTURE_ADDRESS_MIRROR_ONCE
        case .repeat: return D3D11_TEXTURE_ADDRESS_WRAP
        case .mirrorRepeat: return D3D11_TEXTURE_ADDRESS_MIRROR
        // Zero outside the texture is a border of transparent black.
        case .clampToZero, .clampToBorderColor: return D3D11_TEXTURE_ADDRESS_BORDER
        }
    }
}
