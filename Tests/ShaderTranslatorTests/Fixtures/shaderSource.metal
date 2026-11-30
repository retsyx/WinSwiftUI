#include <metal_stdlib>
using namespace metal;

struct CADQuadOut { float4 position [[position]]; };
struct CADMaskOut { float4 position [[position]]; float sectionDistance; };
struct CADPointOut { float4 position [[position]]; float size [[point_size]]; float sectionDistance; };
struct CADMaskUniforms { float4x4 modelViewProjection; float4 remap; float4 channel; float4 localSectionPlane; };
struct CADHighlightUniforms {
    float4 selectedColor;
    float4 hoverColor;
    float4 hoverHaloColor;
    float4 inkColor;
    float4 backgroundColor;
    float referenceHeight;
    float verticesEnabled;
    float hasHighlights;
    float frameHeight;
    int4 highlightArea;
};

constant float cadEdgeHoverRadius = 1.5f;
constant float cadEdgeSelectedRadius = 2.0f;
constant float cadEdgeHoverHaloRadius = 2.5f;
constant float cadEdgeSelectedHaloRadius = 2.75f;
constant float cadVertexHoverRadius = 3.5f;
constant float cadVertexSelectedRadius = 4.5f;
constant float cadVertexHoverHaloRadius = 5.5f;
constant float cadVertexSelectedHaloRadius = 6.0f;
constant float cadMaximumEdgeRadius = 2.75f;
constant float cadMaximumRadius = 6.0f;
// Bound the kernel while retaining complete circles at the largest
// supported independent-capture scale (8×), including antialias coverage.
constant int cadMaximumKernelRadius = 49;

vertex CADQuadOut cad_quad(uint vid [[vertex_id]], constant float4 &rect [[buffer(0)]]) {
    float2 corner = float2(float(vid & 1u), float(vid >> 1u));
    CADQuadOut out;
    out.position = float4(mix(rect.xy, rect.zw, corner), 0.0f, 1.0f);
    return out;
}

// Remaps a frame's NDC sub-rectangle onto the pass viewport. Depth and
// w are untouched, so SceneKit's near and far clipping still applies.
static float4 cad_mask_clip(float3 position, constant CADMaskUniforms &u) {
    float4 clip = u.modelViewProjection * float4(position, 1.0f);
    float2 center = (u.remap.xy + u.remap.zw) * 0.5f;
    float2 extent = (u.remap.zw - u.remap.xy) * 0.5f;
    clip.xy = (clip.xy - center * clip.w) / extent;
    return clip;
}

float cad_mask_section_distance(float3 point, float4 plane) {
    float4 position = float4(point, 1.0);
    float magnitude = dot(abs(position), abs(plane));
    return dot(position, plane) - 9.536743e-07 * max(1.0, magnitude);
}

vertex CADMaskOut cad_mask_vertex(const device packed_float3 *positions [[buffer(0)]],
                                  constant CADMaskUniforms &u [[buffer(1)]], uint vid [[vertex_id]]) {
    CADMaskOut out;
    float3 point = float3(positions[vid]);
    out.position = cad_mask_clip(point, u);
    out.sectionDistance = cad_mask_section_distance(point, u.localSectionPlane);
    return out;
}

vertex CADPointOut cad_point_vertex(const device packed_float3 *positions [[buffer(0)]],
                                    constant CADMaskUniforms &u [[buffer(1)]], uint vid [[vertex_id]]) {
    CADPointOut out;
    float3 point = float3(positions[vid]);
    out.position = cad_mask_clip(point, u);
    out.size = 1.0f;
    out.sectionDistance = cad_mask_section_distance(point, u.localSectionPlane);
    return out;
}

fragment float4 cad_mask_fragment(CADMaskOut in [[stage_in]], constant CADMaskUniforms &u [[buffer(1)]]) {
    if (in.sectionDistance > 0.0) { discard_fragment(); }
    return u.channel;
}

// Coverage minus its four-neighbor interior is the projected outline.
// Reads clamp to this batch's region, which is padded inside the frame
// and coincides with the frame edge where a large surface is clipped.
fragment float4 cad_contour(CADQuadOut in [[stage_in]], texture2d<float, access::read> mask [[texture(0)]],
                            constant int4 &region [[buffer(0)]]) {
    int2 last = region.zw - 1;
    int2 p = clamp(int2(in.position.xy) - region.xy, int2(0), last);
    float2 covered = step(0.5f, mask.read(uint2(p)).rg);
    float2 interior = covered;
    interior = min(interior, step(0.5f, mask.read(uint2(max(p - int2(1, 0), int2(0)))).rg));
    interior = min(interior, step(0.5f, mask.read(uint2(min(p + int2(1, 0), last))).rg));
    interior = min(interior, step(0.5f, mask.read(uint2(max(p - int2(0, 1), int2(0)))).rg));
    interior = min(interior, step(0.5f, mask.read(uint2(min(p + int2(0, 1), last))).rg));
    return float4(covered - interior, 0.0f, 0.0f);
}

static float cad_scale(constant CADHighlightUniforms &u) {
    return clamp(u.frameHeight / max(u.referenceHeight, 1.0f), 0.125f, 8.0f);
}

static int cad_radius(float scale, constant CADHighlightUniforms &u) {
    float maximumRadius = u.verticesEnabled > 0.5f ? cadMaximumRadius : cadMaximumEdgeRadius;
    return min(cadMaximumKernelRadius, int(ceil(maximumRadius * scale + 0.5f)));
}

// Highlight-area textures map the area's first pixel to texel zero; no
// seed lies outside the area, so reads stop at its edges.
fragment float4 cad_highlight_horizontal(CADQuadOut in [[stage_in]], texture2d<float, access::read> seeds [[texture(0)]],
                                         constant CADHighlightUniforms &u [[buffer(0)]]) {
    int2 center = int2(in.position.xy);
    int lastColumn = u.highlightArea.z - u.highlightArea.x;
    float scale = cad_scale(u);
    bool verticesEnabled = u.verticesEnabled > 0.5f;
    int radius = cad_radius(scale, u);
    float4 best = float4(65504.0f);
    int first = max(-radius, -center.x);
    int last = min(radius, lastColumn - center.x);
    for (int dx = first; dx <= last; ++dx) {
        // RG are selected/hover edges; BA are selected/hover vertices.
        float4 seed = seeds.read(uint2(center + int2(dx, 0)));
        float distance = float(dx) * float(dx);
        if (seed.r > 0.01f) { best.r = min(best.r, distance); }
        if (seed.g > 0.01f) { best.g = min(best.g, distance); }
        if (verticesEnabled) {
            if (seed.b > 0.01f) { best.b = min(best.b, distance); }
            if (seed.a > 0.01f) { best.a = min(best.a, distance); }
        }
    }
    return best;
}

// `local` is a pixel's position within the highlight area.
static float4 cad_distances(int2 local, texture2d<float, access::read> horizontal, float scale,
                            constant CADHighlightUniforms &u) {
    int radius = cad_radius(scale, u);
    int lastRow = u.highlightArea.w - u.highlightArea.y;
    int first = max(-radius, -local.y);
    int last = min(radius, lastRow - local.y);
    float4 best = float4(65504.0f);
    for (int dy = first; dy <= last; ++dy) {
        best = min(best, horizontal.read(uint2(local + int2(0, dy))) + float(dy) * float(dy));
    }
    return sqrt(best);
}

// Applies each style layer in order. `color` is premultiplied by the
// combined layer coverage, `transmittance` is what remains of the base.
static void cad_layer(thread float3 &color, thread float &transmittance, float4 layer, float coverage) {
    float alpha = coverage * layer.a;
    color = mix(color, layer.rgb, alpha);
    transmittance *= 1.0f - alpha;
}

static float4 cad_highlight(float4 distance, float scale, constant CADHighlightUniforms &u) {
    float3 color = float3(0.0f);
    float transmittance = 1.0f;
    // A one-pixel transition preserves the same logical widths on Retina
    // and independent agent captures, without changing the seed geometry.
    cad_layer(color, transmittance, u.hoverHaloColor, saturate(cadEdgeHoverHaloRadius * scale + 0.5f - distance.g));
    cad_layer(color, transmittance, u.hoverColor, saturate(cadEdgeHoverRadius * scale + 0.5f - distance.g));
    bool verticesEnabled = u.verticesEnabled > 0.5f;
    if (verticesEnabled) {
        cad_layer(color, transmittance, u.hoverHaloColor, saturate(cadVertexHoverHaloRadius * scale + 0.5f - distance.a));
        cad_layer(color, transmittance, u.hoverColor, saturate(cadVertexHoverRadius * scale + 0.5f - distance.a));
    }
    // Every selected feature wins over every hovered feature; vertices
    // stay legible where they coincide with a selected edge endpoint.
    cad_layer(color, transmittance, u.inkColor, saturate(cadEdgeSelectedHaloRadius * scale + 0.5f - distance.r));
    cad_layer(color, transmittance, u.selectedColor, saturate(cadEdgeSelectedRadius * scale + 0.5f - distance.r));
    if (verticesEnabled) {
        cad_layer(color, transmittance, u.inkColor, saturate(cadVertexSelectedHaloRadius * scale + 0.5f - distance.b));
        cad_layer(color, transmittance, u.selectedColor, saturate(cadVertexSelectedRadius * scale + 0.5f - distance.b));
    }
    return float4(color, 1.0f - transmittance);
}

fragment float4 cad_highlight_overlay(CADQuadOut in [[stage_in]], texture2d<float, access::read> horizontal [[texture(0)]],
                                      constant CADHighlightUniforms &u [[buffer(0)]]) {
    int2 local = int2(in.position.xy) - u.highlightArea.xy;
    float scale = cad_scale(u);
    return cad_highlight(cad_distances(local, horizontal, scale, u), scale, u);
}

fragment float4 cad_translucent_composite(CADQuadOut in [[stage_in]],
                                          texture2d<float, access::read> accumulated [[texture(0)]],
                                          texture2d<float, access::read> revealage [[texture(1)]],
                                          texture2d<float, access::read> decorations [[texture(2)]],
                                          texture2d<float, access::read> horizontal [[texture(3)]],
                                          constant CADHighlightUniforms &u [[buffer(0)]]) {
    int2 center = int2(in.position.xy);
    float4 sum = accumulated.read(uint2(center));
    float reveal = saturate(revealage.read(uint2(center)).r);
    float coverage = 1.0f - reveal;
    float3 averageColor = sum.rgb / max(sum.a, 1.0e-5f);
    float4 result = float4(averageColor * coverage + u.backgroundColor.rgb * reveal,
                           coverage + u.backgroundColor.a * reveal);
    float4 decoration = decorations.read(uint2(center));
    result = decoration + result * (1.0f - saturate(decoration.a));
    if (u.hasHighlights > 0.5f && all(center >= u.highlightArea.xy) && all(center <= u.highlightArea.zw)) {
        float scale = cad_scale(u);
        float4 highlight = cad_highlight(cad_distances(center - u.highlightArea.xy, horizontal, scale, u), scale, u);
        result = float4(highlight.rgb + result.rgb * (1.0f - highlight.a), result.a);
    }
    return result;
}

// Partially opaque faces, their edges and the highlights, premultiplied
// over the opaque scene already resolved into the target.
fragment float4 cad_partial_composite(CADQuadOut in [[stage_in]],
                                      texture2d<float, access::read> accumulated [[texture(0)]],
                                      texture2d<float, access::read> revealage [[texture(1)]],
                                      texture2d<float, access::read> decorations [[texture(2)]],
                                      texture2d<float, access::read> horizontal [[texture(3)]],
                                      constant CADHighlightUniforms &u [[buffer(0)]],
                                      constant uint &decorated [[buffer(1)]]) {
    int2 center = int2(in.position.xy);
    float4 sum = accumulated.read(uint2(center));
    float coverage = 1.0f - saturate(revealage.read(uint2(center)).r);
    float4 result = float4(sum.rgb / max(sum.a, 1.0e-5f) * coverage, coverage);
    if (decorated != 0u) {
        float4 decoration = decorations.read(uint2(center));
        result = decoration + result * (1.0f - saturate(decoration.a));
    }
    if (u.hasHighlights > 0.5f && all(center >= u.highlightArea.xy) && all(center <= u.highlightArea.zw)) {
        float scale = cad_scale(u);
        float4 highlight = cad_highlight(cad_distances(center - u.highlightArea.xy, horizontal, scale, u), scale, u);
        result = highlight + result * (1.0f - highlight.a);
    }
    return result;
}
