#pragma arguments
float4 cadSectionHatchAxis;
#pragma body
float4 cadWorldPosition = scn_frame.inverseViewTransform * float4(_surface.position, 1.0);
float cadBand = dot(cadSectionHatchAxis, cadWorldPosition);
float cadPhase = abs(fract(cadBand) - 0.5);
float cadFeather = max(fwidth(cadBand), 0.01);
float cadHatch = 1.0 - smoothstep(0.067, 0.067 + cadFeather, cadPhase);
_output.color.rgb *= 1.0 - 0.50 * cadHatch * (1.0 - smoothstep(0.1, 0.6, cadFeather));
