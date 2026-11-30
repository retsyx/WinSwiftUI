#include <metal_stdlib>
using namespace metal;

// Shaders for the run-time check (Harness/d3dcheck.cpp). They are not LAD's.
// Each fragment function reports computed values as colours: the pixel in
// column `n` of a float render target carries probe `n`. The harness fills
// the buffers byte for byte as a Swift app would, and compares what comes
// back with numbers worked out independently.

struct ProbeOut { float4 position [[position]]; };

// A strip of four vertices covering the whole target.
vertex ProbeOut probe_quad(uint vid [[vertex_id]]) {
    ProbeOut out;
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

// MARK: The matrix convention

struct MatrixUniforms {
    float4x4 m;
    float4x4 n;
    float4 v;
    float3x3 r;
};

fragment float4 matrix_probe(ProbeOut in [[stage_in]], constant MatrixUniforms &u [[buffer(0)]]) {
    int probe = int(in.position.x);
    // Matrix times column vector.
    if (probe == 0) { return u.m * u.v; }
    // Row vector times matrix.
    if (probe == 1) { return u.v * u.m; }
    // Matrix times matrix, then applied.
    if (probe == 2) { return (u.m * u.n) * u.v; }
    // Indexing gives a column; double indexing is [column][row].
    if (probe == 3) { return u.m[1]; }
    if (probe == 4) { return float4(u.m[2][0], u.m[0][2], u.m[3][1], u.m[1][3]); }
    if (probe == 5) { return transpose(u.m) * u.v; }
    // The constructor takes columns.
    if (probe == 6) {
        float4x4 built = float4x4(u.m[3], u.m[2], u.m[1], u.m[0]);
        return built * u.v;
    }
    // A 3x3 matrix, whose columns sit 16 bytes apart in the buffer.
    if (probe == 7) { return float4(u.r * u.v.xyz, determinant(u.r)); }
    // Compound products.
    if (probe == 8) {
        float4x4 product = u.m;
        product *= u.n;
        return product[2];
    }
    if (probe == 9) {
        float4 w = u.v;
        w *= u.m;
        return w;
    }
    // Component-wise operators stay component-wise.
    if (probe == 10) { return (u.m * 2.0)[1] + (u.m + u.n)[3]; }
    // Scalars fill a matrix in column order.
    if (probe == 11) {
        float2x2 d = float2x2(1.0, 2.0, 3.0, 4.0);
        return float4(d * float2(1.0, 10.0), d[1]);
    }
    // One scalar makes a diagonal matrix.
    if (probe == 12) {
        float3x3 s = float3x3(2.0);
        return float4(s * u.v.xyz, s[1][1] + s[0][1]);
    }
    // A non-square matrix: 2 columns of 3 rows maps a float2 to a float3.
    if (probe == 13) {
        float2x3 t = float2x3(u.m[0].xyz, u.m[1].xyz);
        return float4(t * u.v.xy, 0.0);
    }
    return float4(0.0);
}

// MARK: Buffer layout

// Every member kind LAD or SceneKit puts in a uniform buffer, ordered so that
// Metal's alignment rules insert padding in several places.
struct LayoutUniforms {
    float a;
    float3 b;
    float c;
    packed_float3 d;
    float2 e;
    int f;
    uint g;
    float4x4 m;
    float3x3 n;
    int4 h;
    float2 i;
    float j;
    uint2 k;
    float l;
};

fragment float4 layout_probe(ProbeOut in [[stage_in]], constant LayoutUniforms &u [[buffer(0)]]) {
    int probe = int(in.position.x);
    if (probe == 0) { return float4(u.a, u.c, u.j, u.l); }
    if (probe == 1) { return float4(u.b, 0.0); }
    if (probe == 2) { return float4(float3(u.d), 0.0); }
    if (probe == 3) { return float4(u.e, u.i); }
    if (probe == 4) { return float4(float(u.f), float(u.g), float(u.k.x), float(u.k.y)); }
    if (probe == 5) { return float4(u.h); }
    if (probe >= 6 && probe < 10) { return u.m[probe - 6]; }
    if (probe >= 10 && probe < 13) { return float4(u.n[probe - 10], 0.0); }
    return float4(0.0);
}

// MARK: Textures

// Probe 0 reports the texture's size; probe n reports texel (n, 2).
fragment float4 texture_probe(ProbeOut in [[stage_in]], texture2d<float, access::read> source [[texture(1)]]) {
    int probe = int(in.position.x);
    if (probe == 0) { return float4(float(source.get_width()), float(source.get_height()), 0.0, 0.0); }
    return source.read(uint2(uint(probe), 2u));
}

// MARK: Stage plumbing

struct PlumbingUniforms {
    float4x4 transform;
};

struct PlumbingOut {
    float4 position [[position]];
    float2 uv;
    float size [[point_size]];
    int tag [[flat]];
};

// Vertex pulling from a buffer of unpacked float3 (16 bytes each) and an
// integer varying.
vertex PlumbingOut plumbing_vertex(const device float3 *positions [[buffer(0)]],
                                   constant PlumbingUniforms &u [[buffer(1)]], uint vid [[vertex_id]]) {
    PlumbingOut out;
    out.position = u.transform * float4(positions[vid], 1.0);
    out.uv = positions[vid].xy;
    out.size = 1.0;
    out.tag = int(vid) + 7;
    return out;
}

// Reports what the fragment stage receives: the varyings in the first
// channels, and Metal's position.w (1/w) in the last.
fragment float4 plumbing_fragment(PlumbingOut in [[stage_in]]) {
    return float4(in.uv, float(in.tag), in.position.w);
}

// Reports the window position Metal promises: pixel centre, depth, 1/w.
fragment float4 position_fragment(PlumbingOut in [[stage_in]]) {
    return in.position;
}

// A fragment input that names fewer members than plumbing_vertex produces.
// Metal matches the two structs by member name, so this is legal there.
struct ShortIn {
    float4 position [[position]];
    float2 uv;
};

fragment float4 short_fragment(ShortIn in [[stage_in]]) {
    return float4(in.uv, in.position.xy);
}
