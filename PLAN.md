# Implementation plan

Companion to [DESIGN.md](DESIGN.md), which explains what is being built and why. This file says in what order, by whom, and how far it has got. **The status table is the resume point after an interruption: read it first.**

## Status

Updated as work lands. Newest state wins over anything written further down.

| Work package | State | Evidence / notes |
| --- | --- | --- |
| 0.1 Repository, checkpointing, conventions | done | `Scripts/checkpoint-loop.sh` commits every 10 minutes |
| 0.2 Swift toolchain and environment script | done | Swift 6.4.3; `. .\Scripts\env.ps1; swift --version` |
| 0.3 Toolchain probe | done | `Docs/toolchain-probe.md`; lowering thunk design ran correctly |
| 0.4 Package skeleton and LAD adapter | done | `swift build` passes; shims are `WSU<Name>` with module aliases |
| 1.1 Objective-C compatibility runtime and lowering tool | done for LAD | `swift test`: 27 pass; all 51 LAD sites lower with no diagnostics. Also lowers `@NSApplicationDelegateAdaptor` to pass a factory, since a generic `NSObject` subclass cannot be constructed on Windows. Selector-based Foundation API moves to 1.5A |
| 1.2 Platform seam interface | version 1, both faces | C face: `Bridge/include/WSUBridge.h`, version 1 (171 functions), revised 2026-11-30 with a ruling on each of the bridge's 55 notes (`Bridge/INTERFACE-RULINGS.md`). Swift face: `Sources/WSUPlatform` (`Values.swift`, `Elements.swift`, `Platform.swift`), revised the same day from the headless implementation's findings. The two now state the same rules for hit testing, pointer and key order, focus, cancellation, fields and context menus. The Swift face's last additions from version 1 (text baselines, cursor images, template images, modal menu pop-up, accessibility toggle and range) are being added with the headless platform's implementation of them |
| 1.2R2 The seam, revision 2 | merged 2026-11-30 | Report `Docs/reports/1.2R2-seam-revision-2.md` (by Opus 5.5, PLAN decision 2; the header reviewed by the lead). Header version 2 (`wsu_bridge_version`, 198 functions): what takes a press and what hovers (A1), a window's content insets with the menu bar (A2), gesture phases, live resize and maximum size, the activating press, clearing focus, radio and toggle buttons, mixed check boxes, disabled items, field wrapping and insets and line rectangles, clipping, menu section headers and destructive items, alert sessions, custom accessibility actions, application icon, badge and activation, synchronous rendering, a window's own theme. Rulings on notes 79-140 in `Bridge/INTERFACE-RULINGS.md`. Headless implements all of it (48 new tests); the bridge and `WSUBridgePlatform` follow in 3.16, AppKit and SwiftUI in 3.17 |
| 1.3 / 1.4 Cross-module spine | done | Type names shared between modules, in each module's main file |
| 1.5 Module API declarations (A system, B graphics, C AppKit, D SwiftUI) | done | All four merged into `main` on 2026-11-30. Reports in `Docs/reports/`; each lists decisions still to review. About 30,000 lines of declarations across 17 modules |
| 1.6 Integration: LAD type-checks and links | **done: milestone 1 reached** (2026-11-30 00:53) | `Scripts/build-lad.ps1`: 0 errors (from 4,076), `LAD.exe` links (81 MB). Run, it stops at the first unimplemented member, by name: "WinSwiftUI: main() is not implemented yet". `swift test` on `main`: 268 tests in 35 suites, 0 failures |
| **LAD on the real platform** | **runs on WinUI 3** (2026-11-30 18:05) | `Scripts\build-lad.ps1` builds `LAD.exe` with the bridge beside it; run with `LAD_ROOT` naming a copy of its `Engine` folder, in an empty profile, through `Scripts\snapshot-app.ps1`. The project window opens with LAD's own menus among the standard ones, its header, the Parts sidebar, the SceneKit viewport drawing its grid and orientation cube live through Metal and Direct3D 11, the conversation panel and the prompt editor; LAD's first-launch dialog ("Choose an agent for new designs") appears, found both agents installed, and answering it updates the window. Fixed on the way: a stack's implicit alignment guide passed up as explicit centred the whole workspace on its toolbar. Since 2026-11-30 19:25 (3.16A and 3.17A's item 1 merged) the window holds all its content under the in-window menu bar; answering the dialog shows the live grid, the 5 mm scale, the empty-design placeholder and the model menu. Since 19:55 (3.16B, 3.17A and 3.17B merged, and the menu bar given the title bar's background) the whole window is dark as on a Mac: title bar, caption buttons, menu bar and content |
| First real window | **works end to end** (2026-11-30 18:10) | `Apps/Hello` is a SwiftUI app written as for macOS (`Source/HelloApp.swift`). `Scripts/build-app.ps1 -App Hello` lowers and builds it with the bridge beside it; `Scripts/snapshot-app.ps1 -Actions` runs it, operates its controls through UI Automation (inside its own windows only), and pictures it. On WinUI 3: the menu bar from the scene's commands, the text field, a button, a check box, a slider stretching across its row, a picker, shapes and colours, all laid out as on macOS; typing a name, pressing Greet and unticking the check box change the view as they should. Controls are named by their labels to assistive technology. Fixed on the way: the bridge measured controls that had never been in a window without their templates (3.14D); SwiftUI measured a button by its padding alone, a picker gathered no options from `ForEach`, sliders and fields did not stretch on WinUI, WinUI's check box and switch kept minimum widths; a menu of the bar was renamed after it was made. `WSU_TRACE_MEASURE=1` prints every platform measurement |
| 2.1 `simd` implementation | done | Completed inside work package 1.5B, with 37 tests |
| 2.2 POSIX layer on its own descriptor table | done, merged 2026-11-30 | Report `Docs/reports/2.2-darwin-descriptors.md`; design as built in `Docs/darwin-descriptors.md`. `WSUDarwin` runs on its own descriptor table: files, pipes, FIFOs, `poll`, renames, permissions computed from real access lists, and the glue to `FileHandle`. `FileManager` honours `.posixPermissions` through pins, so LAD's private folders are private even in a shared `%TEMP%`. A `flock` lock outlives its taker in a child that inherits its marker handle. The agent's run: 696 tests pass, 1 skipped (this user may not create symbolic links) |
| 2.6 LAD's tests compile, run in isolation, triage | merged 2026-11-30 | Reports `Docs/reports/2.6-lad-tests.md` and `Docs/reports/lad-tests-triage.md`. LAD's 1,332 tests compile and run one per process: **615 pass**, 217 fail, 405 trap on an unimplemented member, 88 skip themselves, 6 time out. `Scripts/test-lad.ps1` builds them, `run-lad-tests.ps1` runs them (each in its own sandboxed folder, with `WSU_PLATFORM=headless`), `summarize-lad-tests.ps1` makes the tables. The largest blocks: the Metal device (136 tests, phase 4), `NSScreen` and titled windows (91, package 3.8), descriptor calls and `fsync` (about 170, fixed by 2.2 after the run), image encoding (32, package 2.3), fake agents that need a shell and the launcher (66, package 2.5). Next: a new baseline run once the 2.2 follow-up and 3.8 have landed |
| 2.5 Process launch and sandbox | merged 2026-11-30, with follow-up 2.5B | Report `Docs/reports/2.5-process-and-sandbox.md`, with the lead's rulings; design as built in `Docs/process-and-sandbox.md`. The shim's own `Process` (Foundation's is not used: the handle list, the lock markers and the sandbox are all decided in `CreateProcessW`), the launch mapping (virtual executables, the `.exe` rule, `#!` scripts, FIFO arguments, the environment), the reader of sandbox profiles, and `sandbox-exec` as an AppContainer in a job with no child processes and no network, or else an error: there is no unsandboxed fallback. The lead reviewed the sandbox and creation code. LAD's own tests with a shell and Python named: 784 pass (615 at the baseline). 2.5B, by the same Fable agent in `.worktrees/2.5-process`: a less-privileged AppContainer (on this machine `%TEMP%` is open to all application packages), nothing writable that persists between launches, zero bytes in arguments and environment, and the child born in its job. Known limit: no file-size ceiling. First pass reported (`Docs/reports/2.5B-sandbox-followup.md`): zeros, the job, nothing persisting and the venv check pass, but a bare less-privileged AppContainer starts no Python (a manifested DLL's activation context reads `HKLM`) and reaches loopback. Ruled 2026-11-30: less-privileged plus `registryRead`, its registry storage removed before every launch without following links; the package finishes that before it merges. 2.5B merged 2026-11-30 (`Docs/reports/2.5B-sandbox-followup.md`): a less-privileged AppContainer with `registryRead` (the loader's activation contexts read `HKLM`; without it no Python starts, and a bare one reached loopback), its folders and registry storage removed before every launch without following links, zeros cut, the child born in its job, the venv's real interpreter checked where it is, `PYTHONUTF8=1` wherever a Mac's Python would use UTF-8 |
| 2.3 Images and bitmap drawing | merged 2026-11-30 | Report `Docs/reports/2.3-images.md`. ImageIO sources and destinations (PNG, JPEG, TIFF, GIF, BMP), `CGImage`, colour conversion, and bitmap `CGContext` (paths, strokes, clips, transforms, image drawing), in pure Swift over Windows Imaging Component and Direct2D, with no window. Direct2D's methods are called by their slot in the method table, because its C header declares none; the lead accepted that. CoreGraphicsTests 67 and ImageIOTests 29 pass. Open: no DirectWrite in the toolchain's `WinSDK`, so text drawn into a bitmap needs a route |
| 2.4 Network over Winsock | merged 2026-11-30 | Report `Docs/reports/2.4-network.md`. `NWListener` and `NWConnection` over Winsock in pure Swift: one I/O thread on `WSAPoll`, every callback on the app's queue. A listener binds exactly the address asked for and shares no port (tested: other addresses of the machine are refused, a second bind fails); its sockets are not inherited by child processes. NetworkTests: 35 pass, among them LAD's own exchange with `URLSession`. Open: `POSIXErrorCode` on Windows lacks the socket codes (`EADDRINUSE` and the rest), so they are reported as the nearest classic code until the general layer has Darwin's full list |
| 3.4 SwiftUI runtime core | core and commit step done | `Sources/SwiftUI/Runtime`: nodes, update pass, layout engine, state and observation links, preferences, identity, and since 2026-11-30 the commit step (`Commit.swift`, `Resolve.swift`): a node that shows something owns a platform element, and after each pass the element tree is made to agree, pushing only what changed. Text, shapes, colours, dividers and the effect modifiers own elements; colours, styles, fonts, paths and text are resolved to the platform's values. `swift test --filter SwiftUITests`: 224 pass, 21 of them the commit step's against the headless platform. Design and rules in `Docs/runtime-architecture.md`. Next, by the lead, after 3.8: `NSHostingView`, representables, scenes and `App.main()` |
| 3.1 Spike: WinUI bridge | done | `Spikes/WinUIBridge/run-autotest.ps1`: 10 of 10 checks pass. Findings in `Docs/winui-bridge-spike.md` |
| 3.2 Spike: renderer, part one (shader translator) | done | Merged 2026-11-30. All 9 of LAD's shader entry points and all 10 SceneKit modifier snippets translate and compile with `fxc`; 48 of 48 run-time checks pass on Direct3D 11. Re-run on `main` by the lead: `swift test --package-path Spikes\ShaderTranslator` (106 pass) and `Spikes\ShaderTranslator\Harness\run.ps1`. Findings in `Docs/shader-translator-spike.md` |
| 3.3 Native bridge, first slice | merged 2026-11-30 | Report `Docs/reports/3.3-bridge-core.md`. `WSUBridge.dll` implements windows, elements (container, text, shape, image), input, accessibility, fonts and text, paths and shapes, images and `wsu_element_render`; 70 functions of later slices fail with "not implemented". `Bridge/tests/run-tests.ps1`: 192 checks. Pointer input is not reached by the automated tests (`Bridge/tests/ManualInput.exe` is for a person). Next slices: controls and fields, menus, dialogs, clipboard, drag and drop, scrolling, canvas, swap chain |
| 3.5 SwiftUI runtime: remaining layout views | merged 2026-11-30 | Report `Docs/reports/3.5-swiftui-layout.md`. Grid, lazy stacks and grids, `ScrollView` and its reader, `GeometryReader`, `ViewThatFits`, split views, layout and effect modifiers, `Image`, and the views built from others. `alignmentGuide` and the grid cell modifiers are now public. Open: `scrollTo` does not find `ForEach` identifiers; a `Form` in the columns style, macOS's default, is one column (the grouped style is done); the shape-view types behind `.border` have no node |
| 3.6 SwiftUI runtime: lifecycle and data flow | merged 2026-11-30 | Report `Docs/reports/3.6-swiftui-lifecycle.md`. `onAppear`, `task`, `onChange`, preferences, `onGeometryChange`, `@AppStorage` (with a poll, since Foundation on Windows posts no defaults notification), `@SceneStorage`, focus state and focused values, environment styles, and the handler modifiers. Open: `onReceive` is not declared; `EnvironmentValues.isFocused` is not set |
| 3.7 Headless platform | merged 2026-11-30; follow-up running | Report `Docs/reports/3.7-headless-platform.md`. `HeadlessPlatform` in `Sources/WSUPlatform/Headless`: records everything, measures by arithmetic, and lets a test act as the user. `swift test --filter WSUPlatformTests`: 159 pass. The same agent is now bringing it in line with the revised protocols (`pointerCanceled`), in `.worktrees/3.7-headless-platform` |
| 3.8 AppKit runtime core | merged 2026-11-30 | Report `Docs/reports/3.8-appkit-runtime.md`. `WSUAppKit` connected to the platform: application and termination, windows with delegate calls in AppKit's order, an element per view, drawing recorded into canvases, input dispatched through `sendEvent` and `hitTest`, tracking areas, dragging destinations, pasteboards, screens, and the hooks the SwiftUI runtime uses. AppKitTests: 67 pass on `main`. Known to stop a real app: Auto Layout traps in the display pass (3.13C), and LAD's launch reaches `NSDockTile.display()` (3.13B) |
| 3.9 Bridge: in line with header version 1 | merged 2026-11-30 | Report appended to `Docs/reports/3.3-bridge-core.md`. The bridge implements version 1 for its first slice plus the clipboard. Input runs on the bridge's own hit testing, mirroring the headless platform. `Bridge/tests/run-tests.ps1`: 296 checks, of which one fails on `main` until 3.14A adds a stub for a function the header gained afterwards |
| 3.10 SwiftUI elements (A: leaves and interaction; B: controls and menus) | merged 2026-11-30 | Reports `Docs/reports/3.10A-swiftui-leaves.md` and `3.10B-swiftui-controls.md`. `Image` (symbols as Segoe Fluent glyphs, every one LAD names mapped), `ScrollView`, `Canvas`, `help`, `onHover`, accessibility; `Button` and its styles, `Toggle`, `TextField`, `Picker`, `Slider`, `ProgressView`, `Menu`, context menus, focus, shortcuts. `swift test --filter SwiftUITests` on `main`: 319 pass. Both reports list gaps in the platform protocols, which wait for the next revision of the seam |
| 3.11 SwiftUI on AppKit | done but for the items listed | By the lead, with 3.11B by Opus 5.5. Hosting (`Runtime/Hosting.swift`), scenes and `App.main()` (`Scenes/SceneRuntime.swift`), and each window's menu bar from its scene's commands (3.11B, merged 2026-11-30; report `Docs/reports/3.11B-commands-menu-bar.md`): the standard File, Edit, View, Window and Help menus as Windows arranges them, command groups placed in them, commands evaluated like views with the window's environment and focused values. A hosting view performs SwiftUI keyboard shortcuts as key equivalents, a sheet in front first. `NSColor(_: Color)` keeps dynamic colours dynamic. Opened URLs go to the window that claims them or open a new one, and reach `onOpenURL`; starting the app again opens a window when there is none. The standard About panel is an alert with the bundle's facts. How the layer works is in `Docs/runtime-architecture.md`, "Scenes". Open, the lead's: scene storage kept across launches; Undo and Redo in the standard menus; a sheet presented from inside a sheet |
| 3.12 SwiftUI presentations, drag and drop | merged 2026-11-30 | Report `Docs/reports/3.12-swiftui-presentations.md`. `alert` (with text fields), `sheet`, `popover`, `onDrag`, `onDrop`. A presentation's content is a second host laid out at its ideal size; the binding is the truth. Since the merge, by the lead: in an AppKit window a sheet is an AppKit sheet window (`NSWindow.beginSheet`), so AppKit views inside it are shown, and keyboard shortcuts reach presented content. Open, waiting on the seam's next revision: a shown sheet cannot be resized on screen, and an alert cannot be dismissed by the app. AppKit views inside a popover are still not shown |
| 3.13 AppKit breadth (A: controls and containers; B: menus, alerts, panels; C: Auto Layout) | all merged 2026-11-30 | Reports `Docs/reports/3.13A-appkit-controls.md`, `3.13B-appkit-menus.md`, `3.13C-autolayout.md`. A: controls over the platform's, fields with a real field editor, `NSTextView` driving the platform's editor, scroll, split and stack views, focus in step with the platform's. B: menus with validation, the main menu as every window's bar, alerts, file panels, the colour panel, system and dynamic colours, dragging out, sheets. C: a Cassowary solver behind `NSLayoutConstraint`, the anchors and layout guides, with lexicographic priorities; a required conflict breaks one constraint with a diagnostic and never crashes. Open: a window does not resize itself to its content's constraints; baseline anchors; Escape in a text view does not reach the platform; radio buttons show as check boxes until the seam's revision 2; AppKit's own input dispatch does not reach views inside a sheet |
| 3.14 The rest of the bridge (A: controls; B: menus and dialogs; C: drawing surfaces; D: measuring detached controls) | all merged 2026-11-30: every function of the header is implemented | Reports `Docs/reports/3.14A-bridge-controls.md`, `3.14B-bridge-menus-dialogs.md`, `3.14C-bridge-surfaces.md`, `3.14D-bridge-measure.md`. D: a control is measured through a twin in a hidden live tree, so it measures exactly as it will be shown, in or out of a window; the app starts once that tree is live. **Every lookup in the bridge's tests now refuses windows of other processes** (one of 3.14B's tests had acted on the focused element of the user's desktop at about 04:20 on 2026-11-30; the rule is in `CLAUDE.md`). `Bridge\tests\run-tests.ps1`: 673 checks, 0 failed, in Release and Debug |
| 3.15 The Swift platform over the bridge | merged 2026-11-30 | Report `Docs/reports/3.15-bridge-platform.md`. `WSUBridgePlatform` implements every protocol of `WSUPlatform` on `WSUBridge.dll`, loaded at run time through a table generated from the header (`Scripts/generate-bridge-table.ps1`); linking the module makes the bridge the default platform. `Scripts/test-bridge-platform.ps1` runs one set of scenarios against the bridge (97 checks) and the headless platform (80). The lead reviewed the callback and lifetime model: contexts are boxes with weak owners, cleared in the bridge before they are freed, and one-time callbacks are tokens. Next: link it into LAD's adapter once the bridge slices (3.14) have landed |
| 4.1 Metal over Direct3D 11 | merged 2026-11-30 | Report `Docs/reports/4.1-metal.md`. Metal works on Direct3D 11, on hardware and on WARP: device, buffers, textures, samplers, depth-stencil states, libraries through the shader translator (now `Sources/ShaderTranslator`), pipelines, command buffers on deferred contexts with one submission queue, every encoder call LAD makes, and `CAMetalLayer` over a composition swap chain or its own textures. MetalTests: 70 pass on each kind of device. Nothing LAD calls in Metal traps |
| 4.2 SceneKit: cameras, geometry and hit testing | merged 2026-11-30 | Report `Docs/reports/4.2-scenekit-geometry.md`. Projection for both camera kinds, `projectPoint`, `unprojectPoint`, the frustum queries, hit testing on the CPU through a bounding-volume hierarchy per geometry (a later pick on 100,000 triangles takes under 0.1 ms), and `SCNPlane`, `SCNBox`, `SCNSphere`. SceneKitTests: 69 pass. The renderer has no viewport until 4.3 sets one; `SCNRenderer.prepare` still traps and is the first thing LAD reaches once a Metal device exists, so 4.3 starts with it |
| 4.3 SceneKit renderer on Metal | merged 2026-11-30 | Report `Docs/reports/4.3-scenekit-renderer.md`. `SCNRenderer` draws into the caller's Metal passes: one scene snapshot per frame under the transaction lock, pipelines found not made per draw, constant, physically based, Lambert, Blinn and Phong materials, every blend mode and depth setting LAD uses, ambient, directional and omni lights, shader modifiers with arguments (every one of LAD's compiles and draws), renderer delegates given the frame's exact matrices, `prepare` after which a frame compiles nothing, and `snapshot`. SceneKitTests: 115 pass on WARP. **Of LAD's 212 rendering tests, 66 went from trapped to passed and none stops in SceneKit any more;** 49 of the 63 still trapped stop in `NSBitmapImageRep` and `lockFocus` (package 5.2). Not yet: textures, shadows, spot lights, implicit animation |
| 4.4 The layer in a window | attach done | By the lead, at the 4.1 merge: a view whose layer is a `CAMetalLayer` gets a swap-chain element, and the layer is given it with `_attach(to:)` while the view is in a window. Still to do once a real window shows a frame: resize and scale changes on the render thread, checked on screen |
| 2.7 LAD's CAD runtime on Windows | merged 2026-11-30, with follow-up 2.7B | Report `Docs/reports/2.7-python-runtime.md`, with the lead's rulings; recipe in `Apps/LAD/Runtime/`. A Windows x64 payload (standalone Python 3.14.10 and all 45 of LAD's pinned distributions at the same versions, every download checked against a committed hash) in the shape LAD's unmodified installer accepts; LAD's own runtime check passes on it and `worker.py` builds geometry; 349 of LAD's 375 engine tests pass, none of the rest failing in the payload. Shims in the payload give the agent server the POSIX it uses. **Found: LAD rejects every build, because the worker reports paths with backslashes and LAD compares strings.** 2.7B, by the same Fable agent in `.worktrees/2.7-python-runtime`: pathlib paths in Foundation's form in the worker's process, canonical paths from the general layer's directory lookups, and LAD's build tests through the real worker. 2.7B merged 2026-11-30 (`Docs/reports/2.7B-runtime-followup.md`): LAD's worker writes the paths it reports in Foundation's form (`lad_worker_paths.py`); Foundation's directory lookups return the disk's own spelling (`FoundationCompat/DirectoryLookups.swift`, pinned; junctions kept); `run-lad-tests.ps1 -RuntimePayload` / `-InstalledRuntime`; with the runtime, LAD's "runtime is missing" failures go from 89 to 0 |
| 5.2 AppKit's bitmaps and image drawing | merged 2026-11-30 | Report `Docs/reports/5.2-appkit-bitmaps.md`. `NSBitmapImageRep` (from data, from a `CGImage`, from bitmap planes in every 8- and 16-bit layout), encodings through ImageIO, `colorAt`/`setColor`, `NSImage` decoding without a platform, `lockFocus`, `draw(in:)`, bitmap graphics contexts with paths, colours and transforms drawing through Core Graphics. LAD's rendering tests: 158 to 207 passing, 63 to 9 trapped. Still missing: text drawn into a bitmap (Core Graphics has no DirectWrite), `cacheDisplay` (3.17A) |
| 5.1 Quick Look's preview view | merged 2026-11-30 | Report `Docs/reports/5.1-quicklook.md`. `QLPreviewView` draws images fitted and centred, decoded off the main thread at the size drawn, and a placeholder naming any other file. Since, by the lead: AppKit pushes a view's accessibility role, label, value and help to its element, and `NSImage` draws a `CGImage` of any readable pixel layout |
| 3.16 The bridge and its Swift platform at revision 2 (A: windows, input, the application; B: controls, fields, menus, alerts, accessibility, rendering) | both merged 2026-11-30 | Reports `Docs/reports/3.16A-bridge-windows.md`, `Docs/reports/3.16B-bridge-controls.md`. 932 bridge checks pass in Release and Debug; all 198 functions exported; `WSUBridgePlatform` refuses a version-1 DLL. Note 155 corrected ruling 109 (the miter limit is passed unchanged) | Two Opus 5.5 agents in `.worktrees/3.16A-bridge-windows` and `.worktrees/3.16B-bridge-controls`, each doing the native and the Swift side of its items |
| 3.17 AppKit and SwiftUI on revision 2 (A: AppKit; B: SwiftUI) | both merged 2026-11-30 | Reports `Docs/reports/3.17A-appkit-r2.md`, `Docs/reports/3.17B-swiftui-r2.md`. Two Opus 5.5 agents in `.worktrees/3.17A-appkit-r2` and `.worktrees/3.17B-swiftui-r2`, against the headless platform. First: a window's content under the menu bar (LAD's 40 points) |
| 2.8 Paths in a Mac app's form | merged 2026-11-30 with 2.8B | Report `Docs/reports/2.8-mac-path-form.md`; design as built `Docs/path-form.md`. Inside the app every absolute path is `/C:/…` (pins on `URL.path`, the lookups, `Bundle`, `NSString`, `getcwd`, `realpath`); everything that takes a path accepts it; at every boundary to another program it is Windows' again (the launcher, embedded paths included; LAD's agent messages through an app-specific pin; LAD's runtime). Fixed LAD's recent projects, save location, agent workspace paths, Codex's `imageView` images, and (in LAD's runtime) the sandboxed worker's own `0o700` folders. Cost: LAD's fake agents, Python scripts on the system's Python, cannot open `/C:/…` (2.9) |
| 2.9 A Mac's `/tmp`, and a Mac's `python3` in the test environment | merged 2026-11-30 | Report `Docs/reports/2.9-mac-environment.md`. `/tmp` and its relatives name the user's temporary folder where a path reaches the file system or another program; a mapped `/usr/bin/python3` gets a site file that opens Mac paths, writes Unix line endings and maps the test's programs; the agent tests' time-outs were a Windows hang (a child inheriting a stdin pipe its parent is reading cannot start), fixed; parallel sandbox grants lost each other's entries, fixed with a session lock. LAD on the agent's branch: 1165 of 1332 (1098 on `main` with current shims) |
| 2.10 A Mac's file semantics, the rest | merged 2026-12-01 | Report `Docs/reports/2.10-mac-file-semantics.md`. A file the app holds through `FileHandle` may be removed or renamed, as on a Mac; `replaceItemAt` (LAD's autosave and migration); extended attributes over NTFS named streams; `.eventTracking` and `.modalPanel` run the default mode in app modules; `python3` on the test shell's `PATH`. LAD's whole suite on the agent's runs: 1188 → 1199 of 1332 |
| 3.19 What AppKit still lacked for LAD | merged 2026-12-01 | Report `Docs/reports/3.19-appkit-odds.md`. Hiding and unhiding the app; full screen through the seam's second amendment to version 2 (`wsu_window_set_full_screen`, `full_screen_changed`); marked text; undo in text views and the window, and the Edit menu's Undo and Redo; Escape in SwiftUI content; the window buttons' and an outside click's hit tests; a text view's size in a scroll view. 7 more of LAD's tests pass |
| 3.18 SwiftUI content seen from AppKit | all five merged 2026-11-30 (`Docs/reports/3.18E-textfield.md`: a `TextField` in a hosting view is an `NSTextField`; `SecureField` added) | Design `Docs/design/swiftui-seen-from-appkit.md` (proposal by an Opus 5.5 agent, with probes; section 9 is the lead's ruling: synthetic clicks are hit-tested by the platform, through a new seam query `wsu_window_element_at`, an amendment to version 2). Five packages: A, AppKit groundwork (the clip view kept inside its document, `postEvent`/`nextEvent`, platform events marked, common run-loop modes); B, a SwiftUI `ScrollView` as a real `NSScrollView` (LAD's scroll anchor and drag scrolling); C, AppKit mouse events into SwiftUI. Then D, one stand-in view per control, and E, `TextField` as `NSTextField`. Reports `Docs/reports/3.18A-appkit-groundwork.md`, `3.18B-scrollview.md`, `3.18C-appkit-events.md`. With B, LAD's Parts-list scroll anchor and drag scrolling work, and 6 of the 11 scroll-dependent tests pass (from 0); with D (`Docs/reports/3.18D-stand-ins.md`), 13 more (all the Parts sidebar's interaction tests, the motion slider). WinUI's slider is at least 32 points high at every size, where a Mac's mini slider is about 15. Cannot be done on Windows Foundation: `.eventTracking` as a common run-loop mode (`CFRunLoopAddCommonMode` is not exported), which keeps `testStationaryDragScrolls…` red |
| Automation channel | merged 2026-12-01 | `Docs/automation.md`. A tool drives an app's own windows from inside its process (a named pipe of the user's own, `WSU_AUTOMATION`): pointer, keys, text, scroll, magnify, waiting for idle. `Scripts\snapshot-app.ps1` speaks it. Orbit and zoom of LAD's viewport are checked through it |
| The bridge and the foreground | merged 2026-12-02 | Notes 156 to 160. Only `wsu_window_show` with `activate` and the user activate a window; tools run apps in the bridge's background mode (`WSU_BACKGROUND=1`), in which nothing takes the system's foreground while the app sees itself active. Also `occlusion_changed` for show and hide, slider heights by control size, canvas text of mixed sizes. 1149 bridge checks |
| Packaging | merged 2026-12-02 | DESIGN.md 5.4. `Scripts\package-app.ps1`: a release build as a folder that runs with nothing installed (it carries the Swift runtime, the Visual C++ runtime and the Windows App Runtime), with licence texts, and install and uninstall scripts for the current user. `Scripts\check-package.ps1` proves a copy loads nothing from outside itself and Windows: LAD's opened and built the bundled example. Not done: a run on a second machine, code signing, a licence file for WinSwiftUI itself |
| File packages (seam version 4) | merged 2026-12-02 | `Bridge/INTERFACE-RULINGS.md`, "Version 4"; notes 161 to 164. A file dialog chooses a file package (a `.lad` design, a folder) where it would have entered it, and asks before one is replaced; an app's own `Info.plist` lies beside its program (`Scripts\app-info-plist.ps1`), so `Bundle.main` has LAD's identifier and its declared types. On the real window File > Open opens a design and Save New replaces one. 1171 bridge checks |
| LAD with an agent, on the real window | **works with the real Claude Code** (2026-12-02) | `Apps/LAD/Rehearsal` (README): a stand-in for the CLI runs the whole path without an agent or an account, 41 checks (`rehearse.ps1 -Scenario wrapped`). It found what stopped a task on Windows: LAD's instructions overflow a command line (now by file, `Apps/LAD/Overlay/AgentCommandLine.swift`), a folder listing failing while the folder changes, a default's value opened as a document, a text view's dynamic colour, a stopped task's children left running (an unsandboxed child is born in a job; `terminate()` ends it), bracket keys not typing. Then decision 3's one prompt, through the installed CLI on Opus 5.5 at Medium: a 40 x 30 x 10 mm plate with a 6 mm hole, built on the second try after the agent corrected its own program, validated, rendered and shown, in about a minute |
| Recipes: LAD leaves the repository | merged 2026-12-02 | `README.md`. `Scripts\build-app.ps1`, `test-app.ps1` and `package-app.ps1` take one argument, an app's git URL, its package folder or a recipe (`Scripts\app.ps1`), read the app's own manifest and write the adapter manifest. Everything of LAD's (overlay, runtime, rehearsal, test setup and exclusions, packaging) is in its recipe, a repository of its own beside this one (`WinSwiftUI-LAD`); the submodule is gone, and the build clones LAD at the recipe's commit into `Apps\LAD\Upstream`. `build-app.ps1 ..\WinSwiftUI-LAD` builds `LAD.exe` with its runtime beside it; `Examples\Hello` builds with no recipe |
| LAD's own tests, baseline on `main` | 1269 of 1313 run pass (2026-12-02) | 15 failed, 27 skipped, 1 timed out, 1 crashed, none trapped; 19 that make a symbolic link are not run (decision 2). Earlier: 615, 784, 966, 1068, 1212, 1258. What is left, by cause, in "What comes next" |
| Private files in a private folder | merged 2026-12-07 | `Docs/darwin-descriptors.md`, "Inside a private folder". Codex's elevated sandbox runs commands as accounts of its own and could open nothing LAD made private in its task folder. What is made private inside a folder the layer made private now takes that folder's list, so Codex's grant on the folder reaches it; a chmod that opens such a folder, and a rename out of one, lock what was made private first. A sandboxed launch's entry on a folder inside one leaves it private, so a running child reads what is staged for it later in an output folder nested in a private folder. Checked with Codex's own sandbox on a folder the layer laid out |
| LAD at 9802e97 | merged 2026-12-07 | New for it: `WSUCoreText` (lines on Core Graphics's text engine); `WSUScreenCaptureKit` (the process's own windows, through `PlatformScreenCapture`: PrintWindow on the bridge, software on the headless platform); SwiftUI `shadow` (every leaf casts it) and `transition` (kept); `backingAlignedRect`; a view's `cgContext` (a bitmap of the view); a child window ordered in with its parent; a view's sublayers and `CAShapeLayer` drawn (`Runtime/LayerTree.swift`); windows that are not opaque, transparent and letting the pointer through where they draw nothing (bridge version 5). LAD's tests: 1251 of 1440 pass, none that passed at cb2ca35 fails; the region screenshot checked on the real window. Two of LAD's test files do not compile yet (`IOKit.pwr_mgt`; `NSWindow` as `NSMenuItemValidation`) |
| Hiding the pointer | merged 2026-12-07 | `NSCursor.hide`, `unhide` (counted) and `setHiddenUntilMouseMoves` through the platform (bridge version 6, `Bridge/src/PointerVisibility.cpp`): the UI thread's cursor display count hides the pointer over the app's windows, and a move anywhere ends hiding until it moves. Escape in LAD's viewport no longer stops the app; LAD's `testEscapeLeavesTheGrabSelectionsAndCameraInPlace` passes |

## What comes next

`AGENTS.md` holds the user's rules for all work. Fable leads since 2026-12-01.

**Where LAD stands.** `LAD.exe` on WinUI opens designs from File > Open and from the command line, installs its runtime with its own installer, builds in the sandbox and shows the model; orbit and zoom work; a request to Claude Code runs end to end and its design appears; `Scripts\package-app.ps1` makes a folder that runs with nothing installed. What the status table does not carry, landed 2026-12-01 and 02: no warnings, and a warning in our own code fails the build; seam version 3; the security review's fixes to the launcher and sandbox; files as a Mac has them, in the launcher and sandbox too (`Docs/mac-file-semantics.md`); text drawn into bitmaps; a file is executable once given the bit (`Docs/darwin-descriptors.md`); the headless platform draws its elements; a keystroke in LAD's prompt no longer lays out the whole window, and neither does a body evaluated again with nothing changed (LAD's workspace when the prompt takes focus), because layout keeps sizes from pass to pass while a node's layout inputs are unchanged (`Docs/runtime-architecture.md`, "Update"; `WSU_TRACE_UPDATE=1` shows each pass's cost); fields neither check spelling nor suggest text, which cost the first key about 100 ms (Bridge note 165).

Nothing is running.

LAD's tests that do not pass (17), by cause:

- **Accepted, the path form** (11): a test compares what a fake agent or a script received, a Windows path as every other program must be given, with LAD's own Mac-form path, or joins Mac-form paths with `:` (`Docs/path-form.md`).
- **Not ours** (2): a Swift toolchain bug on Windows crashes one (an isolated async function taking a 64-byte struct); one's own loop takes about 50 minutes in a debug build.
- **Open** (4): a folder cannot be renamed while the process holds a file open inside it, so LAD never reclaims superseded runtimes; the offline-install test (the payload's `site-packages` layout, and a `.pyc` path past MAX_PATH in the Python child); Git's `bin\sh.exe` holds a child's streams for seconds; `terminate()` cannot be ignored by a child, which one test expects.

Every run of LAD by a tool names its agents: `-codexPath <missing> -claudePath <missing> -agentVendor codex`, or a stand-in's path, from a clean environment (`snapshot-app.ps1 -CleanEnvironment`). Without them LAD finds the user's real agents and starts one to list its models.

Owed: Codex on the real window (its sandbox now reaches the workspace; not rehearsed); `CGEvent.location` of an event made without one; a child window does not move with its parent; LAD's saved-version files still carry Mac-form paths for an agent's own tools; `NSWindow`'s frame arithmetic before launch (traps on the real platform); `NSWorkspace.setIcon` (LAD's package leaves its `.icns` files out because of it); `TextField(axis: .vertical)`; Save Design As from the keyboard; a permission alert's accessory view is white in a dark alert; a focus ring stays on the menu bar after a task; state restoration (`@SceneStorage`, window frames); a body evaluated again still evaluates every body under it, because children are not yet proved unchanged (LAD's workspace: about 10 ms in a debug build); an app's `isContinuousSpellCheckingEnabled` has no route to the platform (the seam's to add); an accessibility pass; the package on a second machine, code signing.

## Decisions

The user's, 2026-12-01:

1. **An app quits when its last window closes**, as Windows apps do, whatever its delegate answers about last windows; it quits through `terminate(_:)`, so it can still ask about unsaved work. Built (`PlatformServices.quitsWithLastWindow`).
2. **Symbolic links are not a customary Windows construction**: LAD's tests that make one are not run (the LAD recipe's `test-exclusions.txt`).
3. **One real prompt may be sent, to Claude, on Opus 5.5 at Medium.** Spent 2026-12-02, after the rehearsal passed (`rehearse.ps1 -Scenario real`, which does not run a second time). No further prompt may be sent without the user's word.

Settled without the user: long paths need no machine setting (measured; `wp/file-semantics-2`). What Opus designed while Fable was unavailable has had its Fable reviews, and their findings are fixed (seam version 3; the launcher and sandbox).

## Ground rules

1. **Target apps are read-only.** Nothing under `Apps/*/Upstream` is ever edited. It is a clone at the commit the app's recipe names.
2. **General layer versus recipe.** Code under `Sources/` implements Apple's documented behaviour and contains nothing app-specific. Anything specific to one app lives in its recipe, outside this repository.
3. **Interfaces first.** A module's public declarations and the seams between modules are written before implementations, and only by Claude Fable or a Fable peer.
4. **Who implements.** Well-specified implementation behind a settled interface may go to Opus 5.5 at Extra High effort. Anything sensitive stays with Fable: the lowering tool, the sandbox, path translation, the concurrency model, and the platform seam.
5. **Proof, not reports.** A work package is done when a command shows it: a build, a test run, or a diagnostic count. The command and its result go in the status table.
6. **Unimplemented API traps by name.** A declared but unimplemented member calls `unimplemented()`, which stops with the member's name. No silent no-ops unless the Apple API is itself a no-op on this platform.
7. **Declarations come from Apple's public documentation.** SDK interface files are not copied.
8. **Checkpoints.** Local commits at least every 10 minutes; never push. Agents working in their own worktree commit there themselves.

## Repository layout

```text
DESIGN.md  PLAN.md  CLAUDE.md
Package.swift                 the general layer
Sources/
  <AppleName>/                one directory per shim; the module is WSU<AppleName>
  ObjectiveC/                 Objective-C compatibility runtime
  FoundationCompat/           Foundation API that Windows Foundation lacks
  Darwin/                     POSIX layer over Win32
  simd/  CoreGraphics/  ImageIO/  UniformTypeIdentifiers/  QuartzCore/
  Metal/  SceneKit/  AppKit/  SwiftUI/  Quartz/  Network/
  Combine/  CryptoKit/        re-exports
  zlib/                       vendored C library
  WSUPlatform/                Swift face of the native bridge
  ObjCLowering/, objc-lower/  the lowering tool: library and executable
Overlay/Standard/             name pins compiled into every app module
Docs/                         probe results
Bridge/                       C++ DLL: WinUI 3, Direct3D 11, system services
Tests/
Examples/Hello/               a macOS SwiftUI app that builds with no recipe
Apps/<Name>/                  what the build makes for an app (ignored by git)
  Upstream/                   the app's clone, at its recipe's commit
  Generated/                  lowered sources
  Package.swift               adapter manifest, written by the build
Scripts/
  env.ps1                     puts the Swift toolchain on PATH
  app.ps1                     what an app or recipe is; lowering, adapter manifest
  build-app.ps1               lower, then build an app
  test-app.ps1                build and run an app's own tests
  package-app.ps1             a folder that runs with nothing installed
  checkpoint-loop.sh
```

## Build pipeline for a target app

1. `objc-lower` reads the app's sources and the overlays, and writes lowered copies to `Apps/<Name>/Generated/<Module>/`. Every output starts with `#sourceLocation`, so diagnostics point at the original file and line.
2. The adapter manifest, written from the app's own, compiles `Generated/<Module>/` against the shims it imports.
3. Excluded files (for LAD, `Platform.swift`) are named in the recipe, never deleted or edited.

A SwiftPM build-tool plugin can wrap step 1 later. A script does it first because it has fewer unknowns.

## Phase 0: foundations

| # | Work | Owner | Done when |
| --- | --- | --- | --- |
| 0.1 | Git repository, ignore rules, checkpoint loop, `CLAUDE.md` | Fable | Loop running; first commit exists |
| 0.2 | Install Swift for Windows; `Scripts/env.ps1` | Fable | `swift --version` prints from a fresh shell |
| 0.3 | Probe file: bridging casts (`as NSString`, `as? NSNumber`, `as CFData`), `@Observable`, parameter packs, `import CoreFoundation`, main-actor closures, global shadowing by in-module declarations | Fable | Results recorded in `Docs/toolchain-probe.md`; DESIGN section 4.4 updated |
| 0.4 | Root package with every module as an empty target; LAD adapter; submodule pinned | Fable | `swift build` succeeds for the empty general layer |

## Phase 1: interfaces (milestone 1, "it compiles")

Goal: every LAD source type-checks and links against the shim, with unimplemented bodies trapping. The count of compiler errors in the LAD build is the progress measure; it must reach zero.

| # | Work | Owner | Done when |
| --- | --- | --- | --- |
| 1.1 | `ObjectiveC` module: `Selector`, method registry, `autoreleasepool`. `objc-lower` tool: `@objc`, `#selector`, registry generation, module bootstrap | Fable (sensitive) | Unit tests for the tool pass; LAD's 51 sites lower; a runtime test sends a selector to a lowered class |
| 1.2 | `WSUPlatform`: the seam to the native bridge (windows, elements, events, text, menus, dialogs, drawing surfaces), with a headless stub implementation | Fable | Compiles; used by the AppKit and SwiftUI spines |
| 1.3 | SwiftUI core spine: `View`, builders, node tree, dynamic-property storage, environment, preferences, layout protocol, scene and command model | Fable | Compiles; a headless test builds a small view tree and lays it out |
| 1.4 | AppKit spine: `NSResponder`, `NSView`, `NSWindow`, `NSApplication`, event types, geometry | Fable | Compiles |
| 1.5A | System declarations: `Darwin`, `Network`, `UniformTypeIdentifiers`, `zlib`, `CryptoKit`, `Combine`, `FoundationCompat`, standard overlay | Fable peer | Each module builds alone |
| 1.5B | Graphics declarations: `simd`, `CoreGraphics`, `ImageIO`, `QuartzCore`, `Metal`, `SceneKit`, `Quartz` | Fable peer | Each module builds alone |
| 1.5C | AppKit declarations for everything LAD uses | Fable peer | Module builds alone |
| 1.5D | SwiftUI declarations for everything LAD uses | Fable peer | Module builds alone |
| 1.6 | Integration: drive LAD's error count to zero; link | Fable | `Scripts/build-lad.ps1` exits 0 |

Dependency order between modules:

```text
ObjectiveC  Darwin  simd  zlib  CryptoKit  Combine  CoreGraphics  UniformTypeIdentifiers  Network
        │
ImageIO   Metal   QuartzCore   FoundationCompat   WSUPlatform
        │
      AppKit
        │
SceneKit   Quartz   SwiftUI
```

## Phase 2: headless core (milestone 2)

Goal: LAD's tests that need no UI or graphics pass (133 files, 832 tests).

| # | Work | Owner |
| --- | --- | --- |
| 2.1 | `simd` implementation and tests | Opus Extra High |
| 2.2 | `Darwin` file-descriptor layer and tests | Opus Extra High; Fable reviews the handle and locking semantics |
| 2.3 | `ImageIO` and `CoreGraphics` image paths over Windows Imaging Component | Opus Extra High |
| 2.4 | `Network` listener and connection over Winsock | Opus Extra High |
| 2.5 | `Process` launch mapping, path translation, sandbox (AppContainer and Job Object) | Fable (sensitive) |
| 2.6 | LAD test target builds and runs; triage into passing, shim gap, and failing by design | Fable |
| 2.7 | Windows Python runtime provisioning for the engine | Fable |

## Phase 3: spikes, run alongside phase 2

| # | Work | Owner | Done when |
| --- | --- | --- | --- |
| 3.1 | WinUI bridge spike: a C++/WinRT DLL with a flat C interface, called from Swift, showing a window with a text box, a menu bar and a swap-chain panel | Fable | Window appears; a Swift callback fires on a click |
| 3.2 | Renderer spike: translate LAD's 236 lines of Metal shader and 9 modifier snippets to HLSL; draw one SceneKit pass on Direct3D 11 | Fable | Shaders compile with the system HLSL compiler; a triangle mesh renders |

The spikes settle the two interfaces most likely to change: `WSUPlatform` and the Metal object model.

## Phase 3 proper: first window (milestone 3)

Goal: LAD's workspace window appears with real layout, menus and settings. The design is `Docs/runtime-architecture.md`.

| # | Work | Owner |
| --- | --- | --- |
| 3.3, 3.9 | Native bridge: first slice, then in line with header version 1 | Opus Extra High |
| 3.4 | SwiftUI runtime core and commit step | Fable |
| 3.5, 3.6 | SwiftUI layout views; lifecycle and data flow | Opus Extra High |
| 3.7 | Headless platform | Opus Extra High |
| 3.8 | AppKit runtime core | Fable peer |
| 3.10 | SwiftUI elements: leaves and interaction; controls and menus | Opus Extra High |
| 3.11 | SwiftUI on AppKit: `NSHostingView`, representables, scenes, `App.main()`, the menu bar | Fable |
| 3.12 | SwiftUI presentations: alerts, sheets, popovers; drag and drop | Opus Extra High |
| 3.13 | AppKit breadth: stock controls, menus, alerts, panels, text | Opus Extra High, after 3.8 |
| 3.14 | Bridge slices: controls and fields; menus, dialogs, drag and drop; canvas and swap chain | Opus Extra High, after 3.9 |
| 3.15 | The Swift platform over the bridge (`WSUPlatform` implemented on `WSUBridge.dll`) | Opus Extra High, after 3.9; Fable reviews the callback and lifetime model |

## Phase 4: viewport (milestone 4)

Goal: a design renders in LAD's viewport; orbit, pan, zoom, selection highlights, section view and translucency work. The design is `Docs/renderer-architecture.md`.

| # | Work | Owner |
| --- | --- | --- |
| 4.1 | Metal over Direct3D 11, with the shader translator brought into the general layer and `CAMetalLayer` | Opus Extra High |
| 4.2 | SceneKit: camera and projection mathematics, bounding volumes, hit testing on the CPU | Opus Extra High |
| 4.3 | SceneKit renderer on Metal: passes, materials and lighting, shader modifiers, renderer delegates | Opus Extra High, after 4.1 |
| 4.4 | The layer in a window: `CAMetalLayer` in an `NSView`, the render thread, resize and scale | Fable, after 3.8 and 4.1 |

## Later phases

They follow DESIGN.md section 7: interaction (5), end to end (6), product (7). Each gets its own work-package table here when the phase before it is under way.

## Briefing rules for delegated work

Every brief names:

- The files to read first: `DESIGN.md`, this file, and the interface files for the module.
- The exact directory the agent owns. It edits nothing else.
- The build command, with its own `--scratch-path` so parallel builds do not collide.
- The checkpoint rule: commit in its own worktree at least every 10 minutes.
- What to report: what was built, the command that proves it and its output, and anything left undone.
