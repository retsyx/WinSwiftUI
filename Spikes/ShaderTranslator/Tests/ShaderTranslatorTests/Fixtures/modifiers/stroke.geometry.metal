#pragma arguments
float cadEdgeViewportHeight;
float cadEdgeJoinsEnabled;
float4 cadStrokeSectionPlane;
#pragma varyings
float cadStrokeSectionDistance;
#pragma body
out.cadStrokeSectionDistance = 0.0;
float cadSectionSlope = 0.0;
bool cadSectioned = any(cadStrokeSectionPlane.xyz != 0.0);
if (cadSectioned) {
    // Clip the actual CAD edge, before its ribbon is widened and aligned to face depth.
    float4 cadWorld = scn_node.modelTransform * _geometry.position;
    float3 cadView = (scn_node.modelViewTransform * _geometry.position).xyz;
    float3 cadScale = abs(cadWorld.xyz) + abs(cadView);
    float cadMagnitude = max(max(cadScale.x, cadScale.y), max(cadScale.z, abs(cadStrokeSectionPlane.w)));
    out.cadStrokeSectionDistance = dot(cadStrokeSectionPlane, cadWorld)
        - 9.536743e-07 * max(1.0, cadMagnitude);
    float4 cadWorldTangent = scn_node.modelTransform * float4(_geometry.normal, 0.0);
    cadSectionSlope = dot(cadStrokeSectionPlane, cadWorldTangent);
}
float cadEdgeWidth = 1.6;
// At a polyline joint the stroke can reach other triangles of its own
// face. Clip those actual triangles to the local stroke rectangle.
if (_geometry.texcoords[0].y >= 2.0) {
    if (cadEdgeJoinsEnabled > 0.5) {
        float3 cadFirst = float3(_geometry.texcoords[1], _geometry.texcoords[2].x);
        float3 cadSecond = float3(_geometry.texcoords[2].y, _geometry.texcoords[3]);
        float4 cadA = scn_node.modelViewProjectionTransform * _geometry.position;
        float4 cadB = cadA + scn_node.modelViewProjectionTransform * float4(cadFirst, 0.0);
        float4 cadC = cadA + scn_node.modelViewProjectionTransform * float4(cadSecond, 0.0);
        float4 cadNeighbor = cadA + scn_node.modelViewProjectionTransform
            * float4(_geometry.normal * _geometry.texcoords[0].x, 0.0);
        if (min(min(cadA.w, cadB.w), min(cadC.w, cadNeighbor.w)) > 1e-8) {
            float2 cadViewport = scn_frame.viewportSize.xy * 0.5;
            float3 cadAnchor = cadA.xyz / cadA.w;
            float3 cadU = cadB.xyz / cadB.w;
            float3 cadV = cadC.xyz / cadC.w;
            cadU.xy = (cadU.xy - cadAnchor.xy) * cadViewport;
            cadV.xy = (cadV.xy - cadAnchor.xy) * cadViewport;
            float2 cadStroke = (cadNeighbor.xy / cadNeighbor.w - cadAnchor.xy) * cadViewport;
            float cadLength = length(cadStroke);
            float cadArea = cadU.x * cadV.y - cadU.y * cadV.x;
            if (cadArea > 1e-6 && cadLength > 1e-4) {
                float cadRadius = 0.5 * cadEdgeWidth * scn_frame.viewportSize.y
                    / max(cadEdgeViewportHeight, 1.0);
                float2 cadAlong = cadStroke / cadLength;
                float2 cadAcross = float2(-cadAlong.y, cadAlong.x);
                float cadLimit = min(cadLength + cadRadius, 4.0 * cadRadius);
                float3 cadPolygon[7] = {
                    float3(0.0, 0.0, cadAnchor.z),
                    float3(dot(cadU.xy, cadAlong), dot(cadU.xy, cadAcross), cadU.z),
                    float3(dot(cadV.xy, cadAlong), dot(cadV.xy, cadAcross), cadV.z)
                };
                // Screen-space depth is affine on the projected plane.
                // Hardware rasterizes the resulting polygon at the same
                // MSAA samples as the other strokes and faces.
                float4 cadLimits = float4(cadRadius, cadLimit, cadRadius, cadRadius);
                int cadCount = 3;
                for (int cadSide = 0; cadSide < 4 && cadCount > 0; ++cadSide) {
                    int cadAxis = cadSide / 2;
                    float cadSign = cadSide % 2 == 0 ? 1.0 : -1.0;
                    float cadBound = cadLimits[cadSide];
                    float3 cadClipped[7];
                    int cadNewCount = 0;
                    float3 cadPrevious = cadPolygon[cadCount - 1];
                    float cadPreviousDistance = cadSign * cadPrevious[cadAxis] + cadBound;
                    for (int cadIndex = 0; cadIndex < cadCount; ++cadIndex) {
                        float3 cadCurrent = cadPolygon[cadIndex];
                        float cadDistance = cadSign * cadCurrent[cadAxis] + cadBound;
                        if ((cadPreviousDistance < 0.0 && cadDistance > 0.0)
                                || (cadPreviousDistance > 0.0 && cadDistance < 0.0)) {
                            float cadT = cadPreviousDistance / (cadPreviousDistance - cadDistance);
                            cadClipped[cadNewCount++] = mix(cadPrevious, cadCurrent, cadT);
                        }
                        if (cadDistance >= 0.0) { cadClipped[cadNewCount++] = cadCurrent; }
                        cadPrevious = cadCurrent;
                        cadPreviousDistance = cadDistance;
                    }
                    cadCount = cadNewCount;
                    for (int cadIndex = 0; cadIndex < cadCount; ++cadIndex) {
                        cadPolygon[cadIndex] = cadClipped[cadIndex];
                    }
                }
                if (cadCount >= 3) {
                    int cadCorner = int(_geometry.texcoords[0].y) - 2;
                    float3 cadVertex = cadPolygon[min(cadCorner, cadCount - 1)];
                    float2 cadOffset = cadVertex.x * cadAlong + cadVertex.y * cadAcross;
                    float4 cadClip = float4(cadAnchor.xy + cadOffset / cadViewport, cadVertex.z, 1.0);
                    float4 cadPosition = scn_node.inverseModelViewProjectionTransform * cadClip;
                    if (abs(cadPosition.w) > 1e-8) {
                        cadPosition /= cadPosition.w;
                        cadClip = scn_node.modelViewProjectionTransform * cadPosition;
                        if (cadSectioned) {
                            // Interpolate the section distance along the projected centerline.
                            // Restore clip W for the hardware's perspective interpolation.
                            float cadDistance = out.cadStrokeSectionDistance;
                            float cadNeighborDistance = cadDistance + cadSectionSlope * _geometry.texcoords[0].x;
                            out.cadStrokeSectionDistance = cadClip.w
                                * mix(cadDistance / cadA.w, cadNeighborDistance / cadNeighbor.w, cadVertex.x / cadLength);
                        }
                        float4 cadViewPosition = scn_node.modelViewTransform * cadPosition;
                        float cadDepthGradient = (scn_frame.projectionTransform[2][2] * cadClip.w
                            - scn_frame.projectionTransform[2][3] * cadClip.z) / cadClip.w;
                        cadClip.z += 2e-6 * abs(cadViewPosition.z) * cadDepthGradient;
                        _geometry.position = scn_node.inverseModelViewProjectionTransform * cadClip;
                    }
                }
            }
        }
    }
} else {
    float4 cadViewPosition = scn_node.modelViewTransform * _geometry.position;
    float4 cadClip = scn_node.modelViewProjectionTransform * _geometry.position;
    float4 cadDirection = scn_node.modelViewProjectionTransform * float4(_geometry.normal, 0.0);
    float2 cadPixels = (cadDirection.xy * cadClip.w - cadClip.xy * cadDirection.w) * scn_frame.viewportSize.xy;
    float cadLengthSquared = dot(cadPixels, cadPixels);
    if (cadLengthSquared > 1e-18 && abs(cadClip.w) > 1e-8) {
        float2 cadAlong = cadPixels * rsqrt(cadLengthSquared);
        float2 cadAcross = float2(-cadAlong.y, cadAlong.x);
        float cadScale = scn_frame.viewportSize.y / max(cadEdgeViewportHeight, 1.0);
        // Square caps extend the endpoint along the projected edge. Extend
        // its depth by the same tangent, otherwise every curved-edge joint
        // cuts into the surface and leaves a tooth in the expanded stroke.
        float cadDepthTangent = (cadDirection.z * cadClip.w - cadClip.z * cadDirection.w) * rsqrt(cadLengthSquared);
        float cadCapDepth = cadEdgeWidth * cadScale * cadDepthTangent * cadClip.w;
        // A nearly view-aligned edge has an unbounded depth tangent. Shrink
        // the cap along that same tangent before it can project hidden edges
        // through a solid face. Bound it to eight times its view-space width,
        // matching the adjacent-plane slope limit below. Retain the full
        // across-edge width and the cap's actual depth direction.
        float cadCapDepthGradient = (scn_frame.projectionTransform[2][2] * cadClip.w
            - scn_frame.projectionTransform[2][3] * cadClip.z) / cadClip.w;
        float cadCapFootprint = abs(cadClip.w) * cadEdgeWidth * cadScale * scn_frame.inverseResolution.y
            / max(abs(scn_frame.projectionTransform[1][1]), 1e-8);
        float cadCapDepthLimit = 8.0 * cadCapFootprint * abs(cadCapDepthGradient);
        float cadCapWeight = abs(cadCapDepth) > cadCapDepthLimit
            ? cadCapDepthLimit / abs(cadCapDepth) : 1.0;
        float cadBoundedCapDepth = clamp(cadCapDepth, -cadCapDepthLimit, cadCapDepthLimit);
        float cadCap = _geometry.texcoords[0].y * cadCapWeight;
        if (cadSectioned) {
            // Carry the plane distance along the projected cap tangent.
            // Keep the value constant across the width of the ribbon.
            float cadSpan = cadCap * cadEdgeWidth * cadScale * cadClip.w * rsqrt(cadLengthSquared);
            out.cadStrokeSectionDistance += cadSpan
                * (cadClip.w * cadSectionSlope - cadDirection.w * out.cadStrokeSectionDistance);
        }
        float2 cadOffset = cadAcross * _geometry.texcoords[0].x + cadAlong * cadCap;
        float2 cadClipOffset = cadOffset * cadEdgeWidth * cadScale * scn_frame.inverseResolution * cadClip.w;
        float cadFallback = _geometry.texcoords[0].y * cadBoundedCapDepth;
        float cadDepthOffset = cadFallback;
        // Match the actual adjacent triangle planes across the complete width
        // too. Keeping a wide ribbon at centerline depth lets curved faces
        // cut repeated teeth into its inner edge. These cached planes use the
        // geometric mesh normals, rather than smoothed lighting normals.
        float3 cadSurfaceNormals[2] = {
            float3(_geometry.texcoords[1], _geometry.texcoords[2].x),
            float3(_geometry.texcoords[2].y, _geometry.texcoords[3])
        };
        bool cadIsCrease = dot(cadSurfaceNormals[0], cadSurfaceNormals[0]) >= 0.5
            && dot(cadSurfaceNormals[1], cadSurfaceNormals[1]) >= 0.5;
        float3 cadEye = scn_frame.projectionTransform[3][3] == 0.0
            ? normalize(-cadViewPosition.xyz) : float3(0.0, 0.0, 1.0);
        bool cadHasSurface = false;
        bool cadHasFrontFace = false;
        for (int cadFace = 0; cadFace < 2; ++cadFace) {
            float3 cadNormal = cadSurfaceNormals[cadFace];
            if (dot(cadNormal, cadNormal) < 0.5) { continue; }
            float3 cadViewNormal = normalize((scn_node.normalTransform * float4(cadNormal, 0.0)).xyz);
            // Either winding gives the same plane depth. At a contact rim
            // the cylinder's underside supplies the plane on the plate side.
            float cadIncidence = dot(cadViewNormal, cadEye);
            cadHasFrontFace = cadHasFrontFace || cadIncidence > 0.0;
            // Bound the depth change near edge-on planes to eight times
            // the ribbon's view-space footprint.
            float cadFacing = abs(cadIncidence);
            if (cadFacing < 0.125) { continue; }
            float4 cadPlane = float4(cadNormal, -dot(cadNormal, _geometry.position.xyz));
            float4 cadClipPlane = transpose(scn_node.inverseModelViewProjectionTransform) * cadPlane;
            if (abs(cadClipPlane.z) < 1e-5 * length(cadClipPlane.xyz)) { continue; }
            float2 cadDepthSlope = -cadClipPlane.xy / cadClipPlane.z;
            float cadSurfaceDepth = dot(cadDepthSlope, cadClipOffset);
            if (cadIsCrease) {
                // A crease's two half-ribbons rasterize independently of the
                // faces they lie on. Convert 1/128 of a physical pixel of XY
                // rounding into depth (zero for a screen-parallel plane).
                float cadRoundingDepth = dot(abs(cadDepthSlope), scn_frame.inverseResolution)
                    * (2.0 / 128.0) * abs(cadClip.w);
                cadSurfaceDepth += copysign(cadRoundingDepth, cadCapDepthGradient);
            }
            if (isfinite(cadSurfaceDepth)) {
                // Ease back to the conservative centerline at silhouettes;
                // switching the full correction on abruptly makes a notch.
                float cadWeight = smoothstep(0.125, 0.25, cadFacing);
                cadSurfaceDepth = mix(cadFallback, cadSurfaceDepth, cadWeight);
                cadDepthOffset = cadHasSurface ? max(cadDepthOffset, cadSurfaceDepth) : cadSurfaceDepth;
                cadHasSurface = true;
            }
        }
        cadClip.z += cadHasFrontFace ? cadDepthOffset : cadFallback;
        cadClip.xy += cadClipOffset;
        // Bound the precision allowance in view space. A constant normalized
        // depth offset grows quadratically with distance under reverse-Z
        // perspective and can pull hidden edges through a smooth front face.
        // Convert a small relative view-depth allowance through the projection
        // derivative, retaining the projection's actual depth direction.
        float cadDepthGradient = (scn_frame.projectionTransform[2][2] * cadClip.w
            - scn_frame.projectionTransform[2][3] * cadClip.z) / cadClip.w;
        cadClip.z += 2e-6 * abs(cadViewPosition.z) * cadDepthGradient;
        _geometry.position = scn_node.inverseModelViewProjectionTransform * cadClip;
    }
}
