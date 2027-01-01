# WinSwiftUI: running macOS Swift apps on Windows, starting with LAD

**Status:** in implementation. Milestone 1 ("it compiles") was reached on 2026-11-30: LAD's unmodified sources compile and link against the shim. PLAN.md has the current state. **Design date:** 2026-11-29.
**Analysed against:** [retsyx/LAD](https://github.com/retsyx/LAD) commit `8c6a808` (2026-11-29).

## 1. Goal and constraints

Build a general shim layer that unmodified macOS Swift apps compile and link against, so that they run as Windows apps. LAD is the first target and decides what gets built first.

- A target app's repository is consumed as-is (a pinned git submodule). No fork, no patches.
- Native Windows UI components are preferred, on WinUI 3. Custom-drawn UI is acceptable where a native component does not fit.
- The UI has to be sensible, not a pixel copy of the macOS chrome.

"General" describes the architecture, not the coverage (section 5.3). The supported API grows one target app at a time.

## 2. Verdict

It is feasible, and it is a large project: on the order of 65–100 thousand lines of shim code (section 8). Three things decide its shape.

1. **LAD cannot be compiled byte-for-byte by a stock Swift toolchain on Windows.** It uses `@objc` and `#selector` (51 sites in 8 files), which the Windows compiler rejects outright. Either the build transforms those constructs on the fly, or the compiler is patched. No shim library can fix this (section 4.1).
2. **The 3D viewport is the hardest part.** It is SceneKit rendering into Metal passes, with Metal shaders compiled from source strings at run time. Windows has no Metal, no SceneKit and no compiler for the Metal Shading Language, so the shim must supply all three for the subset LAD uses (section 6.4).
3. **The rest is wide but conventional.** A SwiftUI-compatible runtime, an AppKit subset, a POSIX layer and assorted system frameworks. Each piece is well understood; the cost is in the breadth.

## 3. What LAD is made of

LAD is a CAD app in which an agent (Codex or Claude Code, run as a subprocess) writes CadQuery programs. A Python worker executes them on OpenCascade, and the app shows the result in a 3D viewport.

| Area | Size | Notes |
| --- | --- | --- |
| Swift app (`Sources/LAD`) | 124 files, about 36,000 lines | The code the shim must compile |
| Tests (`Tests/LADTests`) | 226 files, 1,341 tests, about 46,000 lines | XCTest; usable as a conformance suite |
| Python engine (`Engine/`) | `worker.py` plus mesh tools | CadQuery 2.8 on Python 3.14 |
| Thumbnail extension | 3 files | Quick Look; no direct Windows counterpart |

Modules LAD imports, by number of files:

| Module | Files | Windows situation |
| --- | --- | --- |
| Foundation | 77 | Ships with the toolchain; behaviour differs from macOS in places |
| AppKit | 42 | Does not exist; shim |
| SwiftUI | 33 | Does not exist; shim |
| Darwin | 19 | Does not exist; shim over Win32 |
| simd | 18 | Does not exist; shim in pure Swift |
| CryptoKit | 17 | Re-export [swift-crypto](https://github.com/apple/swift-crypto) |
| UniformTypeIdentifiers | 12 | Small shim |
| ImageIO | 8 | Shim over Windows Imaging Component |
| Combine | 7 | Re-export OpenCombine |
| SceneKit | 6 | Does not exist; shim |
| Metal | 4 | Does not exist; shim over Direct3D 11 |
| CoreGraphics, QuartzCore, Quartz | 3, 1, 1 | Small shims |
| Observation, CoreFoundation | 2, 2 | Ship with the toolchain |
| Network | 1 | Shim over Winsock |
| zlib | 1 | Vendor the C library |

LAD's `import` lines cannot change, so each of these names must resolve on Windows. Section 5.1 explains how.

### SwiftUI surface

About 60 view and support types and about 90 distinct modifiers. Most used: `Text`, `Button`, `HStack`, `VStack`, `Image`, `Color`, `RoundedRectangle`, `ForEach`, `ScrollView`, `TextField`, `Toggle`, `Picker`, `Menu`, `DisclosureGroup`, `Grid`, `GeometryReader`, `LazyVStack`, `ScrollViewReader`, `Canvas`, `Form`.

Beyond plain views it needs:

- Scenes and commands: `WindowGroup` with a value, `Settings`, `Commands`, `CommandGroup`, `CommandMenu`, `@SceneStorage`, `openWindow`, `onOpenURL`.
- State: `@State`, `@Binding`, `@StateObject`, `@ObservedObject`, `@Environment`, `@AppStorage`, `@FocusState`, `@FocusedValue`, `@FocusedObject`, `@Bindable`. The main model (`AppState`, 3,400 lines) is `@Observable`; twelve others are `ObservableObject`.
- Two custom `Layout` types, so the shim must implement SwiftUI's real layout protocol.
- 27 SF Symbols, which need substitutes because Apple's glyphs cannot be shipped.

### AppKit surface

LAD goes well below SwiftUI. It has 17 `NSViewRepresentable` bridges and 6 `NSHostingView` uses, and it subclasses `NSView` (14 times), `NSTextView`, `NSSplitView`, `NSPanel`, `NSColorWell`, `NSImageView`, `NSWindowController` and `NSAccessibilityElement`.

Those subclasses override about 55 distinct members: mouse, scroll, magnify and key events, `hitTest`, `draw`, tracking areas, the drag-destination methods, first-responder handling and accessibility. LAD also uses about 70 distinct members of windows, panels and the application object, plus `NSEvent` local monitors, `NSPasteboard`, `NSCursor`, `NSMenu`, `NSAlert`, `NSSavePanel` and `NSOpenPanel` with accessory views, `NSColorPanel`, `NSBezierPath` and `NSWorkspace`.

### Renderer surface

- **SceneKit:** `SCNRenderer.render(withViewport:commandBuffer:passDescriptor:)` into caller-owned Metal passes. Physically based and constant lighting models, lights, perspective and orthographic cameras, reverse depth, category bit masks, rendering order, blend modes, depth and colour write masks, hit testing, and `SCNNodeRendererDelegate`.
- **Shader modifiers:** 9 SceneKit shader-modifier snippets, written in Metal Shading Language against SceneKit's `_geometry`, `_surface`, `_output`, `scn_node` and `scn_frame` symbols, with custom uniforms set by `setValue(_:forKey:)`.
- **Metal:** LAD's own highlight and compositing passes. 236 lines of Metal Shading Language compiled with `makeLibrary(source:)`, 4× multisampling with resolve, half-float targets, scissor rectangles, and one use of `[[point_size]]`.
- **Threading:** a dedicated render thread drives a `CAMetalLayer`.

### System surface

- **Raw POSIX:** `open` with `O_NOFOLLOW`, `O_CLOEXEC` and `O_DIRECTORY`; the directory-relative `openat`, `mkdirat`, `renameat` and `unlinkat`; `read`, `pread`, `write`, `close`, `fstat`, `fcntl`, `poll`, `pipe`, `flock`, `kill`, `signal`; and the Apple-only `copyfile(COPYFILE_CLONE)` and `renamex_np(RENAME_EXCL / RENAME_SWAP)`.
- **Processes:** `Process`, `Pipe` and `FileHandle`, used through raw file descriptors.
- **Hard-coded macOS assumptions:** `/usr/bin/sandbox-exec`, `/usr/bin/tar`, `/opt/homebrew/bin`, `/Applications/Codex.app`, `venv/bin/python`, `PATH` split on `:`, and an `"arm64"` host architecture constant.
- **Documents:** `.lad` designs are directory packages, a concept Windows Explorer does not have.

## 4. Places where "no changes to LAD" bites

### 4.1 `@objc` and `#selector` (blocker)

Swift on Windows has no Objective-C interoperability. `@objc` fails with "Objective-C interoperability is disabled" and `#selector` fails with "'#selector' can only be used with the Objective-C runtime". Both are errors, not warnings, and both are built into the language, so no shim module can redefine them.

LAD has 29 `#selector` and 22 `@objc` uses across 8 files (31 of the 51 are in `Viewport.swift`). The 22 `@objc` attributes mark the methods the selectors point at. The 29 selectors fall into three groups:

| Use | Count | Avoidable in the macOS code? |
| --- | --- | --- |
| Target/action on `NSButton`, `NSColorWell` and `NSMenuItem` | 13 | No. It is AppKit's only way to connect a control to code. |
| Selector-based `NotificationCenter` observers | 12 | Yes. A closure-based form exists; the selector form is a reasonable style choice. |
| Comparing a selector AppKit passes in, such as `item.action == #selector(paste(_:))` | 4 | No. |

This is ordinary, idiomatic Mac code. Even if the 12 avoidable uses were written differently upstream, the other 17 would remain.

Forcing interop on with `-enable-objc-interop` is not a way out. The Windows standard library and runtime are built without it, and class metadata layout differs between the two modes.

The problem has two halves:

- **Run time.** What a selector means on a platform with no Objective-C runtime. The answer is the same whichever option is chosen: the compatibility layer in section 6.7.
- **Compile time.** How source containing these constructs gets past the compiler. This is where the options differ.

| | A. Build-time rewrite | B. Patched compiler |
| --- | --- | --- |
| How | A SwiftSyntax build plugin emits transformed copies of the affected files into the build directory. `#sourceLocation` keeps diagnostics pointing at the originals. | Fork the Swift compiler so that, without interop, it accepts `@objc` and `#selector` and emits the registry entries itself. |
| App repository | Untouched | Untouched |
| What the compiler sees | A derived copy of the affected files | The app's exact bytes |
| Who can use the shim | Anyone with the stock Swift toolchain | Only those who install our toolchain |
| Cost | Moderate: a few thousand lines plus tests | Large: a compiler fork, a multi-hour toolchain build on Windows, and a rebase for every Swift release |
| Coverage | High but not total. It works from syntax, so a few forms are rejected with a clear error. | Total for the syntax |

**Recommendation:** option A, built as a general component (section 6.7) and not as a LAD workaround. Option B stays available: the runtime's interface is the contract, so a patched compiler could replace the rewriter later with no change to the runtime or to apps.

The main reason is reach. A general shim that needs a custom compiler asks every user to install that compiler, and asks this project to rebuild and re-release it for every Swift version.

### 4.2 `Platform.swift` (blocker on x64)

`Sources/LAD/Platform.swift` is the whole of this:

```swift
#if !arch(arm64)
#error("LAD supports Apple Silicon (arm64) only.")
#endif
```

It contains no code and does nothing at run time. It is a build-time guard: compiling for any processor other than ARM64 stops with that message. On a Mac it prevents Intel builds, which LAD does not support. On x64 Windows it stops the build too, and no compiler flag overrides it.

The options are to leave that file out of the list of files the shim's build compiles, or to support only Windows on ARM64. Leaving it out does not modify it and changes nothing about the app.

**Decided:** the file is excluded, and x64 is the first architecture.

### 4.3 LAD's `Package.swift`

LAD's manifest cannot drive the Windows build. It has no dependency on the shim modules, and it passes macOS-only linker flags for the thumbnail extension. The build reads it (`swift package dump-package`) for the executable target's sources, resources and tests, and writes a manifest of its own that compiles those against the shim (section 5.3).

### 4.4 Bridging casts (verified)

LAD uses `as NSString` (25 times), `as? NSNumber` (27), `as CFData` (8), `as CFDictionary` (8), `as NSURL` (3) and `as CFString` (2). The casts to `NS` types compile and run on Swift 6.4.3 for Windows, so they need no rewriting.

Windows Foundation has no `CoreFoundation` module at all. The shim provides one in which `CFData`, `CFDictionary` and `CFString` alias their `NS` counterparts, which reduces the CoreFoundation casts to the working ones. Full results are in [Docs/toolchain-probe.md](Docs/toolchain-probe.md).

### 4.5 Run-time assumptions

These compile but misbehave unless intercepted:

- **Managed Python runtime.** `Engine/runtime-source.json` and `runtime-wheels-arm64.json` pin a macOS arm64 Python and macOS wheels.
- **Sandbox.** Model programs run under `/usr/bin/sandbox-exec` with `Engine/script.sb`.
- **Paths.** The macOS locations and the `:` separator listed in section 3.
- **Number versus boolean.** LAD tells JSON booleans from numbers with `CFGetTypeID(number) != CFBooleanGetTypeID()` (13 sites). Foundation on Windows does not represent booleans the way macOS does, so this check needs a shimmed implementation.
- **Python engine.** `worker.py` imports the Unix-only `resource` module, and `agent_server.py` calls `select` on pipes, which Windows supports only for sockets.

## 5. Architecture

```text
┌──────────────────────────────────────────────────────────────────────┐
│ App sources (a clone at the recipe's commit, read-only)              │
│   + in-module overlay files: the shim's, and the recipe's            │
├──────────────────────────────────────────────────────────────────────┤
│ Shim modules, which the app sees under Apple's module names          │
│  SwiftUI · AppKit · SceneKit · Metal · QuartzCore · CoreGraphics     │
│  ImageIO · UniformTypeIdentifiers · Quartz · Network · Darwin · simd │
│  Combine (→ OpenCombine) · CryptoKit (→ swift-crypto) · zlib         │
│  WebKit · Accelerate                                                 │
├───────────────────────────┬──────────────────────────────────────────┤
│ UI core (pure Swift)      │ Graphics core (pure Swift)               │
│ view graph, state, layout,│ Metal object model, shader translator,   │
│ focus, gestures, commands │ scene graph, materials, hit testing      │
├───────────────────────────┴──────────────────────────────────────────┤
│ Platform bridge: one C++ DLL with a flat C interface                 │
│  WinUI 3 windows and controls · Direct3D 11 · DirectWrite · WIC      │
│  file dialogs · clipboard · drag and drop · UI Automation · WebView2 │
└──────────────────────────────────────────────────────────────────────┘
```

### 5.1 Build

- `Scripts\build-app.ps1 <app>` builds an app from its git URL, its package folder or a recipe (section 5.3). A git source is cloned to `Apps/<Name>/Upstream`; everything the build makes is under `Apps/<Name>`, which git ignores.
- The app's executable target compiles lowered copies of its sources, minus the recipe's excluded files (for LAD, `Platform.swift`), plus the overlay files, through an adapter manifest the build writes, `Apps/<Name>/Package.swift`.
- **Shim modules do not really carry Apple's names.** A shim is built as `WSUAppKit`, `WSUDarwin` and so on, and the app target is compiled with `-module-alias AppKit=WSUAppKit`, so its `import AppKit` finds the shim.

  The reason: a module actually named `Darwin` makes `#if canImport(Darwin)` true for every package in the build. swift-syntax, swift-crypto and most cross-platform packages use that check to choose their macOS code, and they stop compiling. With aliases, only the app sees Apple's names. This was found and verified during phase 0.
- `Foundation` cannot be aliased, because the shim for it would have to import the real one. Its gaps are filled by a module named `FoundationCompat`, which the lowering tool imports at the top of every app file.
- All semantics live in Swift. Everything that touches WinRT or COM lives in one C++ DLL behind a flat C interface. Swift's C interop is dependable; Swift projections of WinRT are less so (section 10).

### 5.2 The in-module overlay

Shim-owned files compiled into the LAD module itself. Swift resolves an unqualified name to a declaration in the current module before an imported one, so the overlay can replace a name for LAD's code only, without touching LAD's files.

Uses:

- Names that clash: `import Foundation` exposes the C runtime's `close`, `read`, `stat` and more, which collide with the `Darwin` shim's. The overlay pins each to the shim.
- Members Windows Foundation withholds or gets differently, such as `FileHandle.fileDescriptor`.
- App-specific replacements, such as a `Process` that rewrites LAD's launches of `sandbox-exec`, `tar` and `venv/bin/python`.

The limit: this affects unqualified references only. LAD's qualified calls (`Darwin.kill`, `Darwin.write`, `Darwin.fstat`) resolve in the shim's own `Darwin` module, which is fine.

### 5.3 General layer and app adapters

The shim is general in architecture. Its coverage grows one target app at a time.

- **General layer.** The shim modules, the Objective-C compatibility layer and the build plugins. They implement Apple's documented behaviour, not "what LAD happens to need", and contain nothing app-specific.
- **Adapter manifest.** Written by the build from the app's own manifest: the executable target that depends on nothing else, its resources, the test target that depends on it, and the shims its lowered sources import.
- **Recipe.** What an app needs beyond that, kept outside this repository: a folder with `recipe.psd1` (the source and commit, excluded files, the `Info.plist`, scripts run after a build, before the tests and while packaging), an `Overlay` folder and `test-exclusions.txt`. An app that builds as it is has none. LAD's holds the `Platform.swift` exclusion, its overlay, its Python runtime and the provisioning of it, its test setup and exclusions, and its packaging.
- **Overlay.** It has a standard part compiled into every app (`Overlay/Standard`, the name pins) and an app-specific part that lives in the recipe.
- **Coverage.** An API is added when a target app needs it. API that is declared but not yet implemented traps with a message naming it, so gaps are obvious.
- **Subsets.** The shader translator and the SceneKit renderer stay subsets. Input they do not support fails with a clear error.
- **Sources.** Declarations are written from Apple's public documentation. SDK interface files are not copied.

### 5.4 Packaging

`Scripts\package-app.ps1 <app> [-Out <folder>]` builds an app in release configuration and makes a folder that runs on a Windows x64 machine with nothing installed: no Swift toolchain, no Windows App Runtime, no Visual C++ redistributable.

- **Executable.** Linked as a windowed program, with its application manifest and the recipe's icon as resources (the development builds carry the icon too).
- **DLLs.** `WSUBridge.dll`, and exactly the Swift runtime, Foundation and Visual C++ DLLs that the executable, the bridge and the Windows App Runtime import, found by following import tables. Every PE file in the folder is then checked: each import is in the folder or is Windows'.
- **Windows App Runtime.** Carried, as the Windows App SDK's self-contained deployment lays it out: the runtime package's files beside the executable, and each class they provide declared in the executable's manifest for registration-free activation. The bridge loads `Microsoft.WindowsAppRuntime.dll` from beside the executable when it is there; otherwise it loads the bootstrapper and uses an installed runtime, as development builds do, and a missing runtime is reported by name with where to get it (in a dialog too when the program has no console). The runtime package's merged resource index is kept as the app's `resources.pri`: the SDK's build would merge the same component indexes into the app's own, and without one WinUI finds no themes.
- **Resources.** SwiftPM resource bundles go beside the executable, where `Bundle.module` looks first, and the app's own `Info.plist` goes, unedited, where Foundation reads it as `Bundle.main`'s: beside the executable, or in `Contents\` when the recipe lays the app's files out as a Mac app's (Foundation then reads that layout). It gives the bundle's name, its identifier, and the types the app declares, its document packages among them (the development builds put it there too). Anything else is the recipe's.
- **Recipe.** Its `recipe.psd1` names the display name, the scripts that draw the icon and add the app's own files, and the extensions of folders that are the app's documents. LAD's adds its engine, CAD runtime payload and examples under `Contents\Resources`, where `ResourcePaths.root` finds them, and draws its icon at build time from LAD's own `Scripts/make-icon.swift` with the glyph the shim shows for its symbol.
- **Notices.** `CONTENTS.txt` lists the folder and the licences that come with it; the texts are in `Licenses\`.
- **Installing.** `install.ps1` copies the folder to `%LOCALAPPDATA%\Programs\<App>`, adds a Start menu shortcut and, for declared folder extensions, an "Open in <App>" command on such folders (Windows associates apps with files, not folders); `uninstall.ps1` removes them. Neither needs administrator rights, and both take another root, Start menu folder and classes key for testing.

## 6. Components

### 6.1 SwiftUI runtime

A pure-Swift core that is independent of the Windows UI technology:

- `View`, `ViewBuilder`, modifiers, identity and diffing.
- The dependency graph behind `State`, `Binding`, `ObservableObject`, Observation tracking, `Environment` and preferences.
- SwiftUI's layout algorithm: size proposals, stacks, `Grid`, lazy stacks and the `Layout` protocol.
- Focus, gestures, hit testing, keyboard shortcuts, scenes and commands.
- Animation limited to what LAD uses.

Existing projects are references, not drop-ins. OpenSwiftUI aims at source compatibility but runs only on Apple platforms today. SwiftCrossUI has a working WinUI backend but is not source-compatible with SwiftUI.

### 6.2 UI backend

**Decided:** WinUI 3 (Windows App SDK), driven through the C++ bridge.

SwiftUI composites freely: opacity, clip shapes, overlays, arbitrary backgrounds. WinUI is also a composited, windowless scene graph, so the two models match. Classic Win32 controls are separate windows that cannot be clipped or blended, and their dark-mode support is partly undocumented.

The shim owns layout and positions WinUI elements absolutely. "Native" comes in three tiers:

| Tier | Used for | Windows realisation |
| --- | --- | --- |
| 1. Stock controls | Default-styled `Button`, `Toggle`, `Slider`, `Picker`, `TextField`, `TextEditor`, `Menu`, `ProgressView`, `ScrollView`, tooltips, context menus, popovers, alerts, sheets, the menu bar, file dialogs, colour picker | The matching WinUI control or system dialog |
| 2. Native primitives | Custom-styled content: `Text`, shapes, images, LAD's own button styles | TextBlock, XAML shapes, composition clips |
| 3. Custom surfaces | SwiftUI `Canvas`, `NSView.draw(_:)`, the 3D viewport | Direct2D surface; SwapChainPanel for the viewport |

Fallback if WinUI proves unworkable from Swift: the same core with a Direct2D and DirectWrite custom-drawn backend, keeping native menus, dialogs and text input. The backend boundary is designed so this swap does not touch the core.

Known divergences to design for:

- **Menu bar.** The macOS application menu becomes a per-window menu bar. Command-key shortcuts map to Ctrl.
- **Save panel accessory views.** LAD puts a custom `NSView` in the save panel for STEP export options. Windows file dialogs accept only simple added controls, so the shim either maps the checkboxes it finds or shows the options in a separate step.
- **Design packages.** A `.lad` design is a folder. Opening one needs a folder picker, and double-click association needs a shell extension or an archive form.
- **Window chrome.** LAD customises the title bar (`hiddenTitleBar`, `standardWindowButton`). This maps to a WinUI custom title bar.

### 6.3 AppKit subset

The shim's own view tree: `NSResponder`, `NSView` (frames, flipped coordinates, tracking areas, the responder chain), `NSWindow`, `NSPanel`, `NSApplication` and its delegate.

Also needed:

- Events delivered to overridden methods.
- `NSTextView`, `NSScrollView`, `NSSplitView`, `NSMenu`, `NSAlert`, the panels, `NSPasteboard`, drag destinations, `NSCursor`.
- `NSColor`, `NSImage`, `NSBezierPath`, `NSGraphicsContext`.
- Both bridging directions: `NSViewRepresentable` and `NSHostingView`.

With no Objective-C runtime, key-value coding is implemented explicitly on the few classes where LAD uses it.

### 6.4 Renderer

**Metal over Direct3D 11.** The subset is devices, buffers, textures, render pipeline states, render passes with multisample resolve, command buffers with completion handlers, and a swap-chain-backed `CAMetalLayer`.

Direct3D 11 is the easiest target. Its clip space, depth range, texture origin and default winding match Metal's, and Windows has a built-in run-time HLSL compiler, which fits `makeLibrary(source:)`. `[[point_size]]` has no Direct3D counterpart and needs point-to-quad expansion.

**Shader translator.** No tool compiles Metal Shading Language to anything Windows can run; every existing cross-compiler goes the other way. The shim needs its own translator to HLSL for the subset LAD uses.

It must be a real parser with type inference, because `matrix * vector` has to become `mul()`. The corpus is small and fixed: 236 lines plus 9 snippets. A lookup table of hand-translated shaders, keyed by source hash, is a possible escape hatch. It would live in the app adapter, not the general layer, and it breaks whenever the app edits a shader.

**SceneKit subset.** A scene graph and forward renderer covering exactly the features in section 3. The shim's own surface shaders are written in the same Metal dialect, with SceneKit's injection points and symbol names, so the modifier snippets splice in and go through the one translator.

Shading will be plausible, not identical to SceneKit. Tests that assert exact pixel values will not pass.

### 6.5 System layer

- **Darwin.** File descriptors over Win32 handles, with emulations of `poll`, `fcntl`, `flock`, `kill`, `copyfile`, `renamex_np` and the directory-relative calls. `RENAME_SWAP` has no atomic Windows equivalent. `O_NOFOLLOW` and inode identity are approximations.
- **Process.** Launch rewriting through the overlay.
- **Network.** `NWListener` and `NWConnection` over Winsock. Their only user is the external-agent server (section 6.6).
- **ImageIO and CoreGraphics.** Image decode, encode and thumbnails over Windows Imaging Component.
- **Run loop.** The main dispatch queue and Swift's main actor are pumped from the Windows message loop.
- **Small pieces.** `simd` in pure Swift; `UTType`; `QLPreviewView`; the file system event source.

### 6.6 Engine and agents

- **Runtime.** Provision a Windows Python 3.14 with CadQuery and point LAD at it through its existing custom-runtime setting, bypassing the built-in macOS installer. All 21 of LAD's platform-specific pinned wheels, CadQuery's OpenCascade binding included, have Windows x64 builds at the same versions, and the same Python 3.14.10 standalone build exists for Windows x64 (checked 2026-11-30). Six of them, including the OpenCascade binding and VTK, have no Windows ARM64 build, which is one more reason x64 comes first.
- **Sandbox.** Map `script.sb` to an AppContainer plus a Job Object: no network, no child processes, read access to the runtime only, write access to the build directory only. This matters. The worker executes agent-written Python, and running it unsandboxed would be a real security regression from the macOS app.
- **Python shims.** A `sitecustomize` module supplies `resource` and a pipe-capable `select`.
- **Agents.** Codex and Claude Code are located through the overlay, since LAD's search paths are macOS ones.

LAD has two MCP servers, and they are different things:

| | Internal | External |
| --- | --- | --- |
| Who runs the agent | LAD launches Codex or Claude Code itself | The user runs their own agent |
| Transport | stdio, to the subprocess | HTTP on `127.0.0.1:47512`, bearer token per client |
| Default | Always on; it is how the app works | Off; enabled in Settings → External Agents |
| Code | `Engine/agent_server.py`, `CADAgentBridge.swift` | `ExternalAgentServer.swift`, `LoopbackHTTPServer.swift` |

The external server is in scope. It costs little beyond the Network shim, and it gives automated tests a way to drive the Windows build over HTTP: build a design, then fetch a render as a PNG.

### 6.7 Objective-C compatibility layer

Windows has no Objective-C runtime, so the shim supplies a small one for the features Mac Swift code leans on. It belongs to the general layer and has two parts.

**Runtime: dispatch by name.**

- A `Selector` type holding an Objective-C-style name such as `clicked:`.
- A registry mapping a class and a selector name to a function that calls the Swift method. Lookup walks up the superclass chain.
- Built on the registry: target/action, `perform`, `responds(to:)`, and actions sent to no particular target, which travel the responder chain.
- Class methods are registered as well, and a class's `perform` sends them. Swift has no class loading to register a framework's class methods at, so a class that adopts `_ObjCResolvesClassMethods` registers them when one is first looked for and not found, as `+resolveClassMethod:` would add it; AppKit's responders do (`NSOpenPanel.perform(NSSelectorFromString("openPanel"))` before any responder exists).
- A class's own `responds(to:)` and `forwardingTarget(for:)`, registered under `respondsToSelector:` and `forwardingTargetForSelector:`, take part as in Objective-C: the first answers every question whether the object responds, and a message the object has no method for goes to the second's result. Apple's Swift offers no `methodSignature(for:)` or `forwardInvocation(_:)`.
- Optional requirements. A requirement Apple declares `@objc optional` has a default implementation here, which does what the framework does when the method is absent. Objective-C decides before the call whether to send one, and so does the runtime: it picks the receiver (the object, the object it forwards to, or none) from the registry, and the call is then an ordinary Swift call on it, so arguments are evaluated once and only if it is made. Absence is known only for a class whose whole hierarchy the lowering saw (an app class hanging from `NSObject`); for any other, the message is sent and the default answers where a Mac would give nil. A window's and the application's messages to their delegates go through the same choice, but are always sent unless the delegate's `responds(to:)` says no; other framework classes still call their delegates directly.
- The selector-based APIs that Foundation lacks on Windows, such as the `NotificationCenter` and `Timer` forms.
- `class_getInstanceMethod` and `class_getClassMethod` answer from the registry, so a framework method that is only a Swift method of the shim is no method, as for a class without it. Replacing an implementation (`method_setImplementation`, `imp_implementationWithBlock`) is not implemented: the shim calls its own methods as Swift does, where no replacement reaches.
- The shim's own framework classes register their standard actions (`paste:`, `insertNewline:` and so on) by hand.

**Lowering: a build plugin that rewrites what the Windows compiler rejects.**

| Construct | Lowering | Needed by LAD |
| --- | --- | --- |
| `@objc func`, `@IBAction` | Attribute removed; a registry entry generated beside the type | Yes |
| An exposed member of a class that is generic, nested in a generic type, or private in another type | A registry entry made when the first instance of each concrete class is made, by a stored property the class's body gains: the module's registrations have no type arguments to give such a class, or cannot name it. Its class members are refused, and so is a member in an extension of it, which Swift on a Mac refuses too | Yes |
| `#selector(...)` | A `Selector` with the derived name. A method of another module's type named without labels, `#selector(NSWindow.center)`, has no declaration here to take them from: its name is its selector if it has no arguments, which the compiler checks from the method unapplied, passed beside the name | Yes |
| `@convention(block)` | Attribute removed: a block is a closure here | Its tests |
| `#keyPath(...)` | The key path as a string | No |
| `@objc dynamic var` | Registry entries for get and set, with change notification | No |
| `@objc(Name)`, `@objcMembers` | Name recorded; members exposed | No |
| `@objc optional` protocol requirements | A requirement with a default implementation; partial support | No |
| `x.requirement?(...)`, an optional requirement of a framework protocol | The runtime's choice of receiver, then an ordinary call: `_objcOptional(x, "sel")?.requirement(...)`. Recognised by name from a table generated from the shim's protocols, unless the module declares a property of that name | Yes |
| A method that implements an optional requirement of a framework protocol | A registry entry, as for `@objc` | Yes |
| `override func responds(to:)`, `forwardingTarget(for:)` | `override` removed unless a superclass in the module declares the method; a registry entry under the Objective-C selector; `super` in their calls becomes NSObject's answer | Yes |
| `NSAttributedString()`, `NSMutableAttributedString()` | `(string: "")`: Windows Foundation's classes do not inherit `NSObject`'s `init()`, and an extension cannot add it | Yes |
| A class that inherits from `UserDefaults` | It inherits from the shim's `_WSUUserDefaults`, the class of every store an app has, which keeps a store where the app's are and saves it moments after it changes: a pin, a member of an extension, can be neither overridden nor called as a superclass's designated initializer | Its tests |
| `UserDefaults()` | `UserDefaults(suiteName: nil)!`, the same store on a Mac, whose initializer the overlay can pin | No |
| `import IOKit.pwr_mgt`, a submodule of a framework the layer has | `import IOKit`: a shim is one Swift module, which has no submodules | Its tests |
| `@Entry` in an extension of `EnvironmentValues` or `FocusedValues` | The property's accessors and its key, as Apple's macro writes them; the compiler infers a type that is not written from the key's default. Other extensions are a build error | Yes |
| Anything it cannot lower | A build error naming the construct and its location | |

Rules for the plugin:

- It works from syntax across the whole module. Where it needs type information, such as which overload is meant or which actor a method is isolated to, it emits code that makes the stock compiler resolve the question. It does not guess.
- It never miscompiles silently. Unsupported forms fail the build.
- Constructs are added to it when a target app needs them, like any other API.

Beyond either option, because they are run-time systems and not syntax: Core Data, nib and storyboard loading, and Cocoa bindings.

The actor-isolation handling needs a prototype before the design is relied on. LAD's `@objc` methods are mostly main-actor isolated, and the generated registry entries must call them without tripping the concurrency checker.

### 6.8 Web pages

`WKWebView` shows its page with Microsoft Edge WebView2, the browser engine Windows 11 comes with (Windows 10 has it with Edge), through the bridge. The engine is reached through the seam (`WebEngine` in WSUPlatform) but belongs to no platform: a page is drawn off screen in the engine's own processes, so the bridge's engine also serves the headless platform, on which an app's tests run.

- **Off screen.** A web view's page lives in a message-only window: never on screen, never active. The app sizes it, loads it, calls scripts in it and takes snapshots of it. A web view placed in a window is not offered yet.
- **What keeps a page apart.** Browser processes and a data folder of the web view's own (in the temporary folder, InPrivate), ended and removed when the web view is let go, and ended with the app. The navigation delegate is asked before a document is requested or a connection made. Requests for the app's URL schemes go to its `WKURLSchemeHandler`. A page's own scripts can be stopped while the app's run in a world the page cannot see. The browser asks nothing on its own account, and nothing a page does opens a window.
- **Not offered.** The persistent data store; pages from the network with their scripts stopped (only pages of the app's own schemes load then); scripts in the page's own world or in a frame; snapshots of a part of the view. Each traps, or fails the load with an error that says so.
- **Where it is not WebKit.** Chromium draws the page. Two differences show in LAD: an SVG `<image>` whose file was not loaded is drawn as a broken-image mark, where WebKit draws nothing; and an SVG image that states a size under a pixel, or beyond some 33 million pixels, is not drawn onto a canvas.
- **Without the WebView2 Runtime** a load fails with an error.

The measurements and rules are in `Bridge/INTERFACE-NOTES.md` (172 to 176, 178 and 180) and `Bridge/INTERFACE-RULINGS.md` (versions 11, 12 and 15).

## 7. Milestones

Each ends in something demonstrable.

| # | Milestone | Exit criterion |
| --- | --- | --- |
| 0 | Toolchain facts | Swift for Windows installed. A probe file records which constructs compile (section 4.4). The decisions in section 11 are made. |
| 1 | It compiles | Every LAD source type-checks and links against stub shims whose bodies trap, with the lowering plugin handling all 51 Objective-C sites. This yields the exact API checklist. |
| 2 | Headless core | LAD's non-UI tests pass: design packages, archives, autosave, agent tool validation, launching the Python worker. |
| 3 | First window | The workspace window renders with real layout, menus and settings. |
| 4 | Viewport | A design renders; orbit, pan, zoom, selection highlights, section view and translucency work. |
| 5 | Interaction | Prompt editor, drag and drop, clipboard, popovers, file dialogs, alerts, colour picker, multiple windows, state restoration. |
| 6 | End to end | An agent session produces a design, the sandboxed worker builds it, and STEP export works. The external-agent server accepts a client. |
| 7 | Product | Accessibility, high-DPI, installer, file association. |

Milestone 1 is the cheapest way to retire uncertainty. It is mostly mechanical, and it turns every unknown about the API surface into a list.

A renderer spike should run in parallel from the start: translate LAD's shaders and draw one SceneKit pass on Direct3D 11. That is where the technical risk is concentrated.

## 8. Rough size

Order-of-magnitude estimates of shim code, not commitments.

| Component | Thousands of lines | Difficulty |
| --- | --- | --- |
| SwiftUI core | 20–30 | High; breadth and subtle semantics |
| WinUI backend and C++ bridge | 8–12 | Medium |
| AppKit subset | 15–20 | Medium to high |
| Metal over Direct3D 11 | 4–6 | Medium |
| Shader translator | 4–6 | High |
| SceneKit subset | 8–12 | High |
| CoreGraphics, ImageIO, UTType, Quartz | 3–5 | Low to medium |
| Darwin, Process, Network, run loop, simd | 6–10 | Medium |
| Build tooling, rewriter, packaging, runtime provisioning | 3–5 | Low to medium |
| **Total** | **about 70–105** | |

A first window showing real content is a matter of weeks. Reaching the end-to-end milestone is a multi-month effort for a small experienced team.

These figures cover what LAD needs. Building it as a general layer adds some structure and testing on top. Coverage beyond LAD is open-ended and is not estimated here.

## 9. Validation

LAD's own test suite is the main instrument: 1,341 XCTest tests in 226 files. Of those, 133 files (832 tests) import no UI or graphics framework, so they become useful as soon as the headless core works. The tests are LAD code too, so they run unmodified.

Track three buckets: passing, failing on a shim gap, and failing by design (exact pixel values, macOS-only behaviour). The third bucket should be an explicit, reviewed list.

## 10. Risks

| Risk | Consequence | Mitigation |
| --- | --- | --- |
| Renderer fidelity and effort | The viewport is LAD's core feature | The shader half is retired: spike 3.2 translated every one of LAD's Metal shaders to HLSL and ran them on Direct3D 11 (`Docs/shader-translator-spike.md`). Lighting fidelity remains; accept plausible rather than identical shading |
| Upstream churn | LAD is active (last commit on the analysis date); new API use breaks the build | Pin the submodule; build against upstream in CI to see breaks early |
| Foundation differences on Windows | Subtle bugs in paths, file attributes and number bridging | LAD's tests; the overlay for targeted fixes |
| Swift-to-WinRT tooling health | The Browser Company's projections have reported problems on recent Swift versions | The C++ bridge avoids depending on them |
| Sandbox parity | Agent-written Python running with user privileges | Treat AppContainer isolation as a release requirement |
| Windows Python stack | Resolved: every pinned wheel exists for Windows x64 | None needed for x64; ARM64 would have to run x64 Python under emulation |
| Path semantics | LAD manipulates POSIX-style paths as strings | Find the cases through tests; virtualise in the overlay where needed |
| Lowering limits | A later app uses an Objective-C form the rewriter cannot handle | Fail the build with a clear error; extend the rewriter; a patched compiler remains the long-term option |

**Licensing.** LAD is AGPL-3.0. A Windows binary that combines LAD with the shim is a derivative work, so the shim's licence must be compatible if binaries are distributed.

## 11. Decisions

Decided (2026-11-29):

- The thumbnail extension is deferred.
- The iCloud default folder is deferred.
- The external-agent server stays in scope (section 6.6).
- `Platform.swift` is excluded from the build. x64 is the first architecture.
- The UI backend is WinUI 3 through the C++ bridge.
- The shim is general, with LAD as the first target (section 5.3).
- `@objc` and `#selector` are handled by the build-time rewriter as the general mechanism, with a patched compiler held in reserve (sections 4.1 and 6.7).

No decisions are open.

## 12. Out of scope

- The Quick Look thumbnail extension and the iCloud default folder, both deferred.
- Pixel-accurate macOS chrome.
- Shading identical to SceneKit.
- Any SwiftUI, AppKit, SceneKit or Metal API that LAD does not use.
