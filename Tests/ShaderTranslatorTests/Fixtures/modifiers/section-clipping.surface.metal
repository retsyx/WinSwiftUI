#pragma arguments
float4 cadSectionPlane;
#pragma body
float4 cadWorldPosition = scn_frame.inverseViewTransform * float4(_surface.position, 1.0);
// A face that seeds the cut lies on its boundary. Allow roundoff from
// reconstructing the world position as well as from the plane equation.
float3 cadScale = abs(cadWorldPosition.xyz) + abs(_surface.position);
float cadMagnitude = max(max(cadScale.x, cadScale.y), max(cadScale.z, abs(cadSectionPlane.w)));
if (dot(cadSectionPlane, cadWorldPosition) > 9.536743e-07 * max(1.0, cadMagnitude)) {
    discard_fragment();
}
