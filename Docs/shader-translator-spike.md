# Spike 3.2: Metal Shading Language to HLSL

Run on 2026-11-30. Code in `Spikes/ShaderTranslator`. It answers the largest open question in DESIGN.md section 6.4: can the shim translate LAD's Metal shaders, and the SceneKit shader modifiers LAD writes, into HLSL that Direct3D 11 compiles and that computes the same thing? It can.

## Result

| Question | Evidence |
| --- | --- |
| Do LAD's own shaders translate and compile? | All 9 entry points of `shaderSource` (3 vertex, 6 fragment) translate, and `fxc` compiles each with no errors and no warnings. |
| Do the SceneKit shader modifiers splice, translate and compile? | All 10 modifiers do, alone and in the combinations LAD builds: 12 sets, 24 shaders, no errors. The only warning is X3556 on two lines of the stroke modifier (see "Warnings"). |
| Is the matrix convention right? | On a Direct3D 11 device, 16 computed values (products both ways, indexing, constructors, transpose, non-square) match numbers worked out separately, and three vertices pushed through `cad_mask_vertex` land on the three predicted pixels. |
| Is the buffer layout right? | A constant buffer with 14 members of 10 kinds, filled byte for byte at Metal's offsets, reads back correctly through a compiled shader. The computed offsets also equal Swift's `MemoryLayout` for the equivalent structs. |
| Does a full pass from the corpus compute the right pixels? | `cad_quad` with `cad_contour`, with `cad_highlight_horizontal`, and with `cad_translucent_composite` (fed by the previous pass) each match a reference on every pixel. |
| Does a SceneKit-style pass run? | The host shader with LAD's recessed-depth and translucent modifiers draws a triangle with the predicted colour and depth. |

Three commands show it:

```powershell
. .\Scripts\env.ps1
swift test --package-path Spikes\ShaderTranslator       # 106 tests, 0 failures
.\Spikes\ShaderTranslator\Harness\run.ps1               # 48 of 48 checks passed
.\Spikes\ShaderTranslator\Harness\mutation-check.ps1    # 10 of 10 mutants caught
```

`run.ps1 -Warp` gives the same 48 of 48 on the software rasterizer. The hardware run was on an NVIDIA GeForce RTX 5070 Ti. `swift test` runs the harness too, as one of its tests.

## What was built

A pure-Swift library with no dependencies (not even Foundation), 4,283 lines, plus a 99-line command-line front end, `msl2hlsl`.

| Part | Lines | What it does |
| --- | --- | --- |
| `Lexer.swift` | 231 | Tokens with line and column. Accepts `#include <metal_stdlib>`; any other directive is an error. |
| `Parser.swift`, `AST.swift` | 1,091 | Recursive descent for the C-like subset: structs, constants, functions, attributes, statements, the full expression grammar. |
| `Sema.swift`, `Types.swift`, `Intrinsics.swift` | 1,189 | Resolves every name and gives every expression a type. Makes each implicit conversion an explicit node. |
| `Layout.swift` | 121 | Metal's size and alignment rules. |
| `HLSLEmitter.swift` | 987 | One self-contained HLSL shader per entry point, with its binding map. |
| `SceneKitShaderHost.swift` | 457 | A stand-in for SceneKit's shader, written in Metal Shading Language, and the splicer for modifiers. |
| `Translator.swift`, `Diagnostics.swift` | 207 | The public interface and the one error type. |

The interface the Metal layer will use:

```swift
let library = try ShaderTranslator.translate(source)      // the counterpart of makeLibrary(source:)
let entry = library.entryPoint(named: "cad_mask_vertex")!
entry.hlsl            // complete HLSL; compile with entry.hlslEntryPoint and entry.profile
entry.bindings        // [(name, kind, metalIndex, register)], kind carries the buffer layout
entry.inputs, entry.outputs       // stage interface: member, type, semantic
entry.pointSizeMember // non-nil: the function writes [[point_size]]
ShaderTranslator.linkErrors(vertex: v, fragment: f)       // empty when the pair can share a pipeline
```

Tests are 1,879 lines of XCTest (106 tests); the run-time harness is 1,119 lines of C++.

## How the translation works

Each Metal function becomes a plain HLSL function with the same body, and each entry point gets a generated wrapper that does the stage plumbing. For `cad_mask_vertex` the output ends:

```hlsl
float4 cad_mask_clip(float3 position, CADMaskUniforms u) {
    float4 clip = mul(float4(position, 1.0), u.modelViewProjection);
    ...
CADMaskOut mtl_cad_mask_vertex(StructuredBuffer<float3> positions, CADMaskUniforms u, uint vid) { ... }

StructuredBuffer<float3> mtl_buffer0 : register(t96);      // Metal buffer(0), read through a pointer

cbuffer mtl_cbuffer1 : register(b1) {                      // Metal buffer(1)
    row_major float4x4 mtl_b1_modelViewProjection : packoffset(c0);
    float4 mtl_b1_remap : packoffset(c4);
    ...
};

struct mtl_cad_mask_vertex_out {
    float sectionDistance : TEXCOORD0;
    float4 position : SV_Position;
};

mtl_cad_mask_vertex_out cad_mask_vertex(uint mtl_vertex_id : SV_VertexID) {
    CADMaskUniforms u;
    u.modelViewProjection = mtl_b1_modelViewProjection;
    ...
    CADMaskOut mtl_result = mtl_cad_mask_vertex(mtl_buffer0, u, mtl_vertex_id);
    ...
}
```

The decisions in the brief, as implemented:

- **Matrices.** A Metal matrix is represented by its transpose. `M * v` is `mul(v, M)`, `v * M` is `mul(M, v)`, `A * B` is `mul(B, A)`, and `m *= n` is written out as `m = mul(n, m)`. `m[i]`, `m[i][j]`, the constructors and `transpose` stay as written. A useful consequence: the type name does not change. Metal's `float4x3` is 4 columns of 3 rows, HLSL's `float4x3` is 4 rows of 3 columns, and the second is the transpose of the first.
- **Buffer layout.** Every constant-buffer member carries a `packoffset` computed from Metal's rules, and matrices are `row_major`. Because `packoffset` cannot reach inside a struct, a `constant T &` parameter becomes loose members, and the wrapper assembles a local `T` from them to pass on (LAD passes `u` whole to helpers such as `cad_mask_clip`). The compiler removes the copy.
- **Bindings.** `constant T &` at `[[buffer(n)]]` is `cbuffer` register `bn`. `const device T *` at `[[buffer(n)]]` is a `StructuredBuffer` at register `t(96 + n)`, above any texture index. `[[texture(n)]]` is `tn`. Each entry point is its own HLSL file, so the stages cannot collide.
- **Stage interface.** `[[position]]` is `SV_Position`, `[[vertex_id]]` is `SV_VertexID`, `[[attribute(n)]]` is `ATTRIBUTEn`, other members get `TEXCOORDn` in declaration order, and a fragment's `float4` result is `SV_Target0`.
- **Textures.** `texture2d<float, access::read>` is `Texture2D<float4>`; `.read(c)` is `.Load(int3(c, 0))`; `get_width()` and `get_height()` call a generated helper around `GetDimensions`.
- **`[[point_size]]`.** The member stays in the function's own struct, is left out of the HLSL output, and is reported.
- **Unknown input.** An unknown function, type, attribute, pragma or directive is a `TranslationError` naming it and its line. Nothing is passed through.

### SceneKit shader modifiers

`SceneKitShaderHost.template` is a 150-line Metal shader that declares `SCNShaderGeometry`, `SCNShaderSurface`, `SCNShaderOutput`, `scn_frame` and `scn_node` with the members LAD uses, a vertex and a fragment function, stub lighting, and marked splice points. `SceneKitShaderHost.translate(modifiers:)` takes the modifiers of one material, keyed by entry point, and:

- puts the `#pragma arguments` of all of them in one struct, bound at `[[buffer(2)]]` in each stage that has a modifier with arguments, and reports its layout for `setValue(_:forKey:)`;
- adds each `#pragma varyings` member to the stage interface struct and zeroes it at the top of the vertex function;
- places each body in a block of its own at its splice point, with its arguments as locals of the same name, so that the snippet reads them bare;
- reports `#pragma opaque` and `#pragma transparent`, which change blending and not the shader;
- maps a translation error back to the snippet and line it came from ("surface shader modifier, line 5: unknown function 'noise3'").

## What it covers and what it rejects

Covered, each with unit tests:

- Types: `bool`, `int`, `uint`, `float`; vectors of 2 to 4 of each; `packed_` vectors; `floatCxR` matrices; structs; fixed-size arrays; `texture2d<T, access>`; `const device T *`.
- Declarations: structs with member attributes, `constant` globals, functions with `vertex`, `fragment`, `static`; parameters by value, `constant T &`, `thread T &` (HLSL `inout`), `const device T *`.
- Statements: declarations with initializers and brace lists, `if`, `for`, `while`, `do`, `return`, `break`, `continue`, `discard_fragment()`.
- Expressions: all C operators including compound assignment and `?:`, swizzles (read and write), indexing of arrays, vectors, matrices and buffers, constructors, C-style casts, calls.
- 44 standard-library functions whose HLSL counterparts mean the same: the 22 the corpus uses and close relatives.
- Attributes: `position`, `point_size`, `attribute(n)`, `flat`, `color(n)`, `buffer(n)`, `texture(n)`, `vertex_id`, `instance_id`, `stage_in`, `front_facing`.

Rejected with a named error:

- Types: `half`, `short`, `char` and their vectors; other texture kinds; `sampler` use and `sample()`.
- Functions not in the table. `pow` and `round` are left out on purpose: HLSL's differ (negative bases; rounding of halves).
- Preprocessor directives other than the Metal include; `switch`; prototypes and overloads; local references and pointers; compute kernels.
- A side effect on the right of `&&` or `||` or in a branch of `?:`. `fxc` evaluates both sides, so the short-circuit meaning would be lost. The corpus has none.
- In a constant buffer: `bool` members (1 byte in Metal, 4 in HLSL), matrices with 2 rows (HLSL puts rows 16 bytes apart), arrays whose elements are not 16 bytes apart, a packed vector that would straddle a 16-byte row.
- Structs read through a `const device` pointer. Scalars and vectors work; a three-component vector is read as four, since it occupies 16 bytes.
- In a modifier: declarations before `#pragma body` (global functions), texture or sampler arguments, default values, the `lightingModel` entry point.

## The run-time check

`Harness/d3dcheck.cpp` creates a Direct3D 11 device with no window, compiles the translated HLSL with `D3DCompile`, draws into off-screen targets and reads them back. Expected values come from C++ written from the meaning of the Metal source, with matrices held column-major as simd holds them; several are literal numbers worked out by hand in the comments.

| Group | Checks | What is compared |
| --- | --- | --- |
| Matrix convention | 16 | `M * v`, `v * M`, `(M * N) * v`, `M[1]`, `M[c][r]`, `transpose`, `float4x4(columns)`, a `float3x3` from a buffer, `determinant`, `M *= N`, `v *= M`, component-wise operators, `float2x2` from scalars, `float3x3(2)`, `float2x3 * float2`. By hand: with columns (1,2,3,4) … (13,14,15,16) and v = (1,2,3,4), `M * v` is (90,100,110,120) and `v * M` is (30,70,110,150). |
| Buffer layout | 13 | 14 members: `float`, `float3` at 16, `packed_float3` at 36, `float2`, `int`, `uint`, `float4x4`, `float3x3`, `int4`, `uint2`. The padding holds garbage, so a wrong offset shows. |
| Textures | 2 | `get_width`, `get_height`, `read` at register `t1`. |
| Vertex placement | 4 | LAD's `cad_mask_vertex` and `cad_mask_fragment`: three `packed_float3` points pulled from a structured buffer and transformed by a scale-and-translate matrix with w = 2 land exactly on pixels (40,12), (20,50), (5,5). Then an indexed draw, the NDC remap and `discard_fragment()`. |
| Stage plumbing | 4 | Varyings, a `[[flat]]` integer, a `float3` buffer with 16-byte elements, the fragment `[[position]]`, and a fragment input that names fewer members than the vertex function writes. |
| Corpus passes | 3 | `cad_contour` on 256 pixels (exact), `cad_highlight_horizontal` on 576 (exact), `cad_translucent_composite` on 576 (to 2e-5), the last reading the previous pass's output. |
| SceneKit pass | 4 | A triangle through the host shader with two modifiers: vertex attributes, three constant buffers, colour and depth. |
| Differences from Metal | 2 | Not checks of the translator: they pin down two Direct3D behaviours the Metal layer must allow for (culling and vertex id, below). |

`mutation-check.ps1` then breaks the HLSL in ten ways (reversed `mul`, `column_major`, a moved `packoffset`, a dropped clamp, an off-by-one loop bound and so on) and confirms the harness fails each time. A check that cannot fail proves nothing; these can.

## What the Metal layer and the SceneKit layer must do

These are differences between Metal and Direct3D that a translator cannot hide. The first three are demonstrated by the harness.

- **Culling.** Direct3D culls back faces by default; Metal does not cull by default. `cad_quad`'s strip is counter-clockwise, so under the default rasterizer state every full-screen pass draws nothing. Create rasterizer state from the Metal cull mode, starting at "none".
- **Vertex id.** Metal's `[[vertex_id]]` counts from the draw's `vertexStart` and includes `baseVertex`. Direct3D's `SV_VertexID` counts from 0. A one-vertex draw starting at vertex 2 pulls element 0. LAD always starts at 0, so nothing is needed yet; a general layer must pass the offset in.
- **Fragment position.** Metal gives a fragment 1/w in `position.w`; Direct3D gives w. The wrapper converts, and the harness checks it. LAD reads only `.xy`.
- **Linking the stages.** Metal matches a fragment input to a vertex output by member name. Direct3D matches by semantic name and expects each varying at the same place in both signatures. The emitter numbers varyings `TEXCOORDn` in declaration order in each function and puts `SV_Position` last, where it cannot shift them. That is right whenever the fragment's varyings are a leading run of the vertex's; the harness confirms that such a fragment input links even when it leaves trailing members out. All 8 pipelines LAD builds, and the SceneKit host, are of this kind. A fragment input that skips or reorders a member would silently receive its neighbour's data, so `ShaderTranslator.linkErrors(vertex:fragment:)` reports such a pair; call it when a pipeline state is made. The general fix is to translate the fragment function against the vertex function's outputs at that point.
- **Buffers read through a pointer.** A Direct3D structured buffer cannot also be a vertex, index or constant buffer, and a Metal buffer does not say what it is for when it is made. The Metal layer must choose the Direct3D buffer kind when the buffer is first bound, or keep one buffer per use. The binding map says which kind each shader wants and the element stride.
- **Constant buffer sizes.** Direct3D wants a multiple of 16 bytes. `constant uint &decorated` is 4 bytes of data in a 16-byte buffer.
- **Slots.** Direct3D 11 has 14 constant-buffer slots per stage; Metal has 31 buffer indices. An index of 14 or more is a translation error. LAD uses 0 to 2.
- **Point size.** LAD's one use writes the constant 1.0, which is the size Direct3D draws a point at anyway. For LAD the reported expansion can be skipped.
- **Modifiers come as a set.** `CADStrokeGeometry.sectionClipping` (a fragment modifier) reads a varying that only the stroke geometry modifier declares. A material's modifiers must be spliced and translated together.

## Traps in HLSL

- `in`, `out` and `point` are HLSL keywords. LAD uses all three as names, and SceneKit's own convention is `in.` and `out.` for varyings. The emitter renames any identifier `fxc` reserves (a list of 155 words, most found by offering each to `fxc`) and never renames onto an existing name.
- An HLSL vector constructor with one scalar argument is an error (X3014), not a replication. `float4(65504.0f)` becomes `(float4)65504.0`.
- An HLSL array initializer must list every element (X3017). `float3 cadPolygon[7] = { a, b, c }` is zero-filled, as C++ does.
- `fxc` gives a `for` variable the scope of the enclosing block and warns when a second loop reuses the name (X3078). The stroke modifier declares `cadIndex` in two loops of one block; each loop is wrapped in braces.
- `fxc` reports X4000, "use of potentially uninitialized variable", when a function returns early inside an `if` that holds a call with `out` parameters (the texture-size query). The warning is false. Writing the early return as `if … else { the rest }` avoids it, so the emitter always does.
- Metal's `float3x3(2.0)` is a diagonal matrix. HLSL has no such constructor, and its cast `(float3x3)2.0` fills every element; the emitter generates a helper.
- HLSL's `sign` returns an integer; `copysign` does not exist and is generated from the bit patterns.
- `fxc` compiles `isfinite` to a real test on the exponent bits, with or without `/Gis`. The stroke modifier depends on it.

## Warnings

The tests fail on any `fxc` warning except one: X3556, "integer divides may be much slower, try using uints". The stroke modifier computes `cadSide / 2` and `cadSide % 2` on signed integers, and the HLSL must do the same. It is advice about speed.

No implicit-truncation warning (X3206) appeared anywhere, and none should: the type checker refuses the vector conversions Metal refuses, and writes every conversion Metal does allow as an explicit cast in the output.

## Surprises in the corpus

- **Nine literals, ten modifiers.** `hatchPattern` is the shared prefix of `hatching` and `hatchLines`. Both reach SceneKit; both are in the tests.
- **The shader text is assembled at run time.** LAD interpolates Swift values into its shader strings, so the literals arrive as Swift prints them: `9.536743e-07` with no suffix, `2.75f`. The lexer has to take every C form. It also means the source is fixed only for a given build of LAD, which weakens the "table of hand translations keyed by hash" escape hatch in DESIGN.md further.
- **A geometry modifier that is a program.** The stroke modifier is 212 lines: a polygon clipper with local arrays written through a running index, nested loops, `continue`, `copysign` and `isfinite`. It translated without special treatment and is the best evidence that the front end is general enough.
- **The decisions held.** Nothing in the brief turned out wrong. Two needed sharpening: "`TEXCOORDn` in declaration order" is only half of stage linking (see above), and "`packoffset` for every member" forces constant-buffer structs to be taken apart and rebuilt.

## What a production version needs

The spike is about 4,300 lines. DESIGN.md's estimate of 4,000 to 6,000 for the translator looks right for LAD; a general one will be nearer 7,000 to 9,000. Beyond the spike:

1. **A link step** at pipeline-state creation: varyings matched by name (today a mismatch is detected, not repaired), the vertex-id offset, and the point-size decision.
2. **More of the language**: samplers and `sample()`, the `half` family, the other texture kinds, structs behind pointers (padded structs or raw buffers), `switch`, prototypes, overloads, a small preprocessor, `[[user(name)]]`.
3. **Lowering for what HLSL evaluates differently**: side effects under `&&`, `||` and `?:` rewritten as `if`; early returns inside loops; the semantic gaps in `pow`, `round` and integer `%` with mixed signs.
4. **The SceneKit side**: real lighting models in the host shader, the rest of `SCNShaderSurface`, texture and sampler arguments, functions declared before `#pragma body`, the lighting-model entry point.
5. **Caching** of translated and compiled shaders by source hash, since `makeLibrary(source:)` runs at start-up.
6. **A wider corpus.** Everything here was driven by one app's 500 lines of shader. A second app's shaders will find the next gaps quickly, and each gap is a clear error rather than bad output.
