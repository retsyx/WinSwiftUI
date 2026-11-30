#pragma arguments
float cadDepthRecess;
#pragma body
float4 cadView = scn_node.modelViewTransform * _geometry.position;
if (scn_frame.projectionTransform[3][3] > 0.5) {
    cadView.z -= cadDepthRecess;
} else {
    float cadDistance = length(cadView.xyz);
    if (cadDistance > 0.0) { cadView.xyz *= 1.0 + cadDepthRecess / cadDistance; }
}
_geometry.position = scn_node.inverseModelViewTransform * cadView;
