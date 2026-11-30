# Fixtures

Metal Shading Language text copied out of LAD (`Apps/LAD/Upstream/Sources/LAD`, commit `8c6a808`). The tests read these files, never LAD's Swift sources.

LAD builds its shader strings at run time with Swift string interpolation. Each interpolation is replaced here by the value it evaluates to, printed the way Swift prints it:

| In LAD | Here |
| --- | --- |
| `\(Float(CADHighlightStyle.hoverEdgeWidth / 2))f` and the nine like it | `1.5f`, `2.0f`, `2.5f`, `2.75f`, `3.5f`, `4.5f`, `5.5f`, `6.0f`, `2.75f`, `6.0f` |
| `\(Int(ceil(Double(CADHighlightStyle.maximumRadius) * 8 + 0.5)))` | `49` |
| `\(CADSectionPlane.renderRoundoff)` (three places) | `9.536743e-07` |
| `\(Float(normalWidth))` | `1.6` |

| File | Source |
| --- | --- |
| `shaderSource.metal` | `CADViewportPasses.swift`, `shaderSource`, lines 903–1133 |
| `modifiers/stroke.geometry.metal` | `CADStrokeGeometry.swift`, `modifier`, line 16 |
| `modifiers/stroke-section-clipping.fragment.metal` | `CADStrokeGeometry.swift`, `sectionClipping`, line 231 |
| `modifiers/recessed-depth.geometry.metal` | `CADViewportPasses.swift`, `recessedDepthGeometry`, line 57 |
| `modifiers/section-clipping.surface.metal` | `CADViewportSectionRendering.swift`, `clipping`, line 10 |
| `modifiers/hatching.fragment.metal` | `CADViewportSectionRendering.swift`, `hatchPattern` (line 24) + the line that makes `hatching` |
| `modifiers/hatch-lines.fragment.metal` | `CADViewportSectionRendering.swift`, `hatchPattern` (line 24) + the line that makes `hatchLines` |
| `modifiers/translucent.fragment.metal` | `Viewport.swift`, `translucentFragment`, line 141 |
| `modifiers/opaque.fragment.metal` | `Viewport.swift`, `opaqueFragment`, line 148 |
| `modifiers/translucent-removal.fragment.metal` | `Viewport.swift`, `translucentRemovalFragment`, line 154 |
| `modifiers/revealage.fragment.metal` | `Viewport.swift`, `revealageFragment`, line 162 |

`hatchPattern` is one string literal in LAD but a prefix of two modifiers, so nine literals make ten modifiers.

`runtime/probes.metal` is not LAD's. It holds the shaders the run-time check uses to read computed values back as pixels.
