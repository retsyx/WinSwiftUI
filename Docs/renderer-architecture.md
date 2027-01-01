# Renderer architecture: Metal and SceneKit on Direct3D 11

This is the design for PLAN.md phase 4 ("viewport"). DESIGN.md section 6.4 gives the reasons for the overall shape; `Docs/shader-translator-spike.md` proved the hardest part. This document fixes the decisions the implementation is written to.

## Layers

```text
App code:  SCNScene, SCNRenderer, its own Metal passes, a CAMetalLayer driven from a render thread
   │
WSUSceneKit            scene graph, forward renderer, hit testing; written against Metal's API
   │
WSUMetal               Metal's objects over Direct3D 11
   │   uses
ShaderTranslator       Metal Shading Language to HLSL (pure Swift), then D3DCompile
   │
Direct3D 11, DXGI      called from Swift through WinSDK.DirectX; no C++ of our own
```

Three rules:

1. **SceneKit is written against Metal's API,** not Direct3D's. It is then platform-independent Swift, it exercises the Metal shim exactly as an app does, and its own shaders are Metal Shading Language, so an app's shader modifiers splice into them and go through the one translator.
2. **The Metal shim owns the Direct3D device.** `MTLCreateSystemDefaultDevice()` works in a process with no window and no platform, which is how LAD's tests use it. The UI bridge needs no device: a `CAMetalLayer` makes its own swap chain and hands it to the platform to show.
3. **Swift calls Direct3D directly.** `import WinSDK.DirectX.Direct3D11` gives the COM interfaces as C structs with a `lpVtbl`; a probe created a device and a buffer that way. A thin internal wrapper (`ComPointer<T>` that releases on deinit, and a few call helpers) keeps the rest readable. No native code is added to the bridge for rendering.

## Metal over Direct3D 11

### Device

- One device per process, made on first use: `D3D11CreateDevice` on the default hardware adapter with BGRA support, feature level 11.0 or better. If that fails, or `WSU_METAL_DEVICE=warp` is set, the software rasterizer (WARP), which makes tests the same on every machine.
- `MTLCreateSystemDefaultDevice()` returns the same object each time. It returns nil only if no device at all can be made.
- The device is free-threaded. The immediate context is not; see "Command buffers".

### Buffers

A Metal buffer does not say what it is for when it is made, and Direct3D wants to know. So an `MTLBuffer` is first of all **CPU memory**: `contents()` points at an allocation the shim owns, for every storage mode an app can see into. Direct3D buffers are made from it when it is bound, one per use (vertex, index, constant, structured), and cached on the buffer.

- **Faithful timing.** Metal's GPU reads a buffer when the command buffer executes, not when a draw is encoded. So the shim uploads at `commit()`: just before a command buffer's commands run, every buffer range the commands use is copied from CPU memory to its Direct3D buffer. An app that fills a buffer after encoding the draw and before committing, which Metal allows, gets what it expects.
- **Constant buffers with offsets.** Metal binds a buffer at an offset; a shader's `constant T &` reads `sizeof(T)` bytes from there. Direct3D 11.0 binds whole constant buffers. Each such binding of each draw takes a small constant buffer from a per-device pool, sized from the shader's binding layout and rounded up to 16 bytes, and it is filled at commit like any other. The pool recycles when the command buffer completes.
- **Structured buffers** (a shader's `const device T *`) are made with the element stride the binding map reports.
- `didModifyRange` is accepted and not needed. Private storage has no `contents()`.

### Textures

- Pixel formats map to DXGI formats from a table covering what LAD uses first: `bgra8Unorm` and its sRGB form, `rgba8Unorm`, `rgba16Float`, `r8Unorm`, `r16Float`, `r32Float`, `depth32Float`, `depth32Float_stencil8`. A depth texture that is also sampled is made typeless with typed views. An unmapped format traps by name.
- `replace(region:…)` uploads at once; `getBytes` first drains the command queue, then reads through a staging copy. Both are synchronous, as Metal's are.
- Multisampled textures (LAD uses 4×) are Direct3D multisampled textures; resolve happens at the end of a pass whose store action asks for it.
- Views, sample counts and usage flags come from the descriptor. `makeTextureView` covers the pixel-format reinterpretations Direct3D allows.

### Shaders

- `makeLibrary(source:options:)` runs the translator and keeps the result. Each function is compiled with `D3DCompile` when a pipeline first needs it, and cached by the hash of its HLSL. A translation or compile error is thrown as Metal throws one, with the translator's message.
- The translator moves from `Spikes/ShaderTranslator` into the general layer as its own target, with its tests. Its harness stays a spike artefact; the Metal shim's tests replace it.
- What the spike said the Metal layer must do, it does: rasterizer state from the Metal cull mode (none by default); the vertex-id offset passed in when a draw starts above zero; `linkErrors` checked when a pipeline is made; point primitives that write a size other than 1 expanded by a generated geometry shader.

### Pipelines and state

- A render pipeline state holds the compiled vertex and pixel shaders, the input layout (from the vertex descriptor and the shader's `stage_in` attributes), and the blend state (from the colour attachments). It checks the attachments' formats and the sample count against the pass at draw time and traps with a message on a mismatch, as Metal's validation does.
- What Metal sets on the encoder, Direct3D keeps in state objects: cull mode, winding, fill mode, depth bias and scissor enable are a rasterizer state; they are made on demand and cached by value on the device. Depth-stencil states likewise, from `MTLDepthStencilDescriptor`. Samplers likewise.
- Clip space, depth range, texture origin and the default winding are the same in Metal and Direct3D 11, so nothing is flipped. Reverse depth is only a clear value and a compare function.
- Slots: Metal's per-stage buffer, texture and sampler indices are mapped to HLSL registers by each function's binding map. Binding happens at draw time, from the encoder's tables through the current pipeline's maps.

### Command buffers and threads

- An `MTLCommandBuffer` records into a Direct3D **deferred context**. Encoders are thin: a render pass begins by setting and clearing targets, and ends by resolving where asked.
- `commit()` finishes the deferred context into a command list and hands it to the device's **submission queue**, one serial queue that owns the immediate context. For each command buffer, in commit order, it uploads the buffer ranges the commands use, executes the command list, presents any drawable registered with `present(_:)`, and then calls the completion handlers. `waitUntilCompleted()` waits for that.
- Everything else that needs the immediate context (texture uploads and read-backs, resizing a swap chain) also runs on the submission queue. No other lock is needed.
- "Completed" means executed and presented, not finished by the GPU. Direct3D 11 has no cheap notice of the latter; nothing in scope needs one. `gpuStartTime` and `gpuEndTime` are the times execution began and ended.
- Metal objects can be used from any thread to the extent Metal's can: one thread at a time per command buffer and encoder; devices, buffers, textures and pipeline states from any thread.

### `CAMetalLayer`

- The layer owns a flip-model swap chain made for composition on the Metal device (`CreateSwapChainForComposition`), in pixels: `drawableSize`. It gives the swap chain to its view's platform element with `PlatformSwapChainElement.setSwapChain(_:)`, on the main thread; the element only shows it. A layer in no window renders to a texture instead, so tests and off-screen use work.
- `nextDrawable()` returns the back buffer as an `MTLTexture`. `present()` is registered with the command buffer and runs on the submission queue after its commands. A change of `drawableSize` resizes the buffers on the submission queue, between frames. Direct3D resizes them only when nothing holds one, and Metal lets a drawable's texture outlive its frame (SceneKit's renderer keeps the last pass it drew into, and with it the texture it resolved into); so when the buffers cannot be resized, a new swap chain of the new size takes the old one's place and goes to the element, and the next drawable has the new size either way.
- The swap chain is stretched to the element's frame by the platform; the layer sets the inverse scale transform so that pixels map one to one at the window's scale.

### What is not built until something needs it

Compute, blit encoders beyond what LAD uses, heaps, argument buffers, indirect draws, tessellation, ray tracing, texture kinds other than 2D and 2D multisample, and the capture and debugging API. Each traps by name.

## SceneKit on Metal

- **Scene graph** (already working): nodes, transforms, geometry sources and elements, materials, cameras, lights.
- **Transactions.** What is changed between `SCNTransaction.begin()` and the outermost `commit()` of a thread reaches renderers, hit tests and projections at that commit, all of it at once; the app's own getters read it at once. An object changed in an open transaction keeps a copy of its values from before, which is what renderers read (`SceneState.swift`). A change outside a transaction takes effect at once: there is no implicit transaction that waits for the run loop.
- **Renderer.** `SCNRenderer.render(withViewport:commandBuffer:passDescriptor:)` draws into the caller's pass. One frame: update world transforms; gather the visible nodes by camera and category bit mask; sort by rendering order, then opaque front to back and transparent back to front; for each geometry element, pick or make the pipeline for (material, geometry layout, pass formats, sample count) and draw. It honours blend modes, depth and colour write masks, `readsFromDepthBuffer` and `writesToDepthBuffer`, double-sidedness and cull mode, `usesReverseZ`, and calls `SCNNodeRendererDelegate` nodes with the encoder.
- **Shading.** The shim's surface shader is written in Metal Shading Language with SceneKit's own symbol names (`_geometry`, `_surface`, `_output`, `scn_frame`, `scn_node`) and splice points for the four modifier entry points. It grows from the spike's stand-in: constant and physically based lighting models, ambient, directional and omni lights, vertex colours, a diffuse texture. A material's modifiers are spliced and translated together; their `#pragma arguments` are filled from `setValue(_:forKey:)`. Shading is plausible, not SceneKit's to the bit.
- **Hit testing** is done on the CPU against the geometry sources: rays from the camera through a point, with the options LAD passes (category mask, back-face culling, first found or all, sorted).
- **`SCNView`** is not needed by LAD, which drives its own `CAMetalLayer`; it traps until an app needs it.

## Testing

- The Metal shim is tested by drawing into off-screen textures on WARP and reading them back: exact values where arithmetic decides them (clears, solid fills, the spike's matrix and layout checks ported from its C++ harness), and bounded differences where rasterization rules do. The tests run in `swift test` like any others and need no window.
- LAD's own shaders and passes are part of the tests, as in the spike.
- SceneKit is tested the same way one level up: a scene, a camera, a frame, and pixels or hit-test results worked out by hand.
- LAD's test suite is the outer check: 136 of its tests stop today at `MTLCreateSystemDefaultDevice()`.
