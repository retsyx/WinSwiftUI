# Triage: LAD's test suite against the shim

Work package 2.6, 2026-11-30, branch `wp/2.6-lad-tests`. LAD's own XCTest suite now compiles against the shim modules, links, and runs with every test in its own process. This report gives the results of that first run and the work list they imply.

## Result in brief

- **The suite has 1,332 tests in 216 test cases** (226 files). DESIGN.md says 1,341; that was a text count. Two independent listings agree on 1,332: SwiftPM's own discovery and the one the lowering tool now generates.
- **615 pass** today, with nothing in the platform, renderer or descriptor layers implemented.
- **405 stop at an unimplemented shim member.** Thirty members account for all of them; the first six for 304.
- **217 fail, 6 time out and 1 crashes** for reasons other than a trap. Two shim defects cause 121 of those 224; the rest are differences between Windows and macOS that the shim has to design for.
- **88 skip themselves,** as they do on a Mac without LAD's native CAD runtime.
- No test was excluded, and the run left nothing outside its temporary folder.

| Outcome | Tests |
| --- | ---: |
| passed | 615 |
| failed | 217 |
| trapped on an unimplemented member | 405 |
| skipped by the test itself | 88 |
| timed out (120 s) | 6 |
| crashed otherwise | 1 |
| **total** | **1,332** |

## How it was run

```powershell
.\Scripts\test-lad.ps1 -Upstream <LAD checkout>\Sources\LAD    # lower and build: exit 0, 0 errors, product linked
.\Scripts\run-lad-tests.ps1 -Jobs 6 -TimeoutSeconds 120        # 1,332 processes, 10.5 minutes
```

`<LAD checkout>` was a copy of the main checkout's `Apps\LAD\Upstream` with the repository's line endings, for the reason under "The checkout" below.

The raw results are in `Apps\LAD\test-results` (ignored by git): `results.jsonl`, one output file per test, `run.json` and `summary.md`. `Scripts\summarize-lad-tests.ps1` rebuilds the summary from them.

A trap prints the member's name and then the Swift runtime's backtrace, which is kept in the test's output file. The backtrace is where the "reached from" column below comes from, and it is most of the run time.

### The checkout

The main checkout's copy of LAD was cloned with `core.autocrlf=true`: 470 of its 515 files have CRLF line endings that the repository does not have. LAD addresses the files of a design by the hash of their bytes, so its shipped example and its format fixture no longer verify ("A design file exceeds its size limit"). The numbers in this report come from a copy with the repository's line endings. Against the checkout as it is, two tests fail that otherwise reach a trap, and nothing else changes. **The submodule should be checked out again with `core.autocrlf=false`.**

## The ranked work list

Every unimplemented member that stopped a test, most tests first. A test stops at the first such member it reaches, so the members behind each of these do not show until it is implemented.

| # | Tests | Member | Declared at | Most often reached from |
| ---: | ---: | --- | --- | --- |
| 1 | 136 | `MTLCreateSystemDefaultDevice()` | Metal/Metal.swift:21 | the tests for 108; `CADSceneView.init(frame:)` for 23; `CADAgentRenderer.renderWithMetadata(…)` for 5 |
| 2 | 64 | `NSScreen.screens` | AppKit/NSApplication.swift:404 | the tests |
| 3 | 27 | `mkdirat(_:_:_:)` | Darwin/Files.swift:79 | `CADAgentWorkspace.parentDescriptor(_:create:)` |
| 4 | 27 | `NSWindow` with a title bar: its title-bar metrics | AppKit/NSWindow.swift:206 | the tests |
| 5 | 26 | `fcntl(_:_:)` | Darwin/Descriptors.swift:91 | `AgentProcessPipes.init(_:readBufferSize:)` |
| 6 | 24 | `CGImageDestinationFinalize(_:)` | ImageIO/ImageIO.swift:219 | the tests (PNG and JPEG fixtures) |
| 7 | 12 | `flock(_:_:)` | Darwin/Descriptors.swift:120 | `EngineBuildArtifacts.create(in:token:containsSTEP:)` |
| 8 | 10 | `NSColor`: resolving a system colour against the appearance | AppKit/NSColor.swift:386 | the tests |
| 9 | 9 | `NSPasteboard.withUniqueName()` | AppKit/NSPasteboard.swift:74 | the tests |
| 10 | 8 | `NSBitmapImageRep.init(bitmapDataPlanes:pixelsWide:…)` | AppKit/NSImage.swift:77 | the tests |
| 11 | 7 | `NSColor`: colour space conversion | AppKit/NSColor.swift:415 | `CADHighlightPalette.linear(_:)` |
| 12 | 6 | `NWListener.start(queue:)` | Network/Network.swift:293 | `LoopbackHTTPServer.start(port:)` |
| 13 | 6 | `openat(_:_:_:)` | Darwin/Files.swift:22 | `CADAgentWorkspace.parentDescriptor(_:create:)` |
| 14 | 5 | `CGImageSourceGetCount(_:)` | ImageIO/ImageIO.swift:68 | `SourceImport.imageSource(_:)` |
| 15 | 5 | `NSWindow.close()` | AppKit/NSWindow.swift:460 | the tests |
| 16 | 5 | `openat(_:_:_:_:)` | Darwin/Files.swift:28 | `CADAgentBridge.write(_:named:in:)` |
| 17 | 5 | `renamex_np(_:_:_:)` | Darwin/Files.swift:67 | `STEPIndividualExport.write(_:parts:to:replaceExisting:)` |
| 18 | 4 | `NSScreen.main` | AppKit/NSApplication.swift:401 | the tests |
| 19 | 3 | `NSColor.init(_: Color)` | SwiftUI/AppKitBridge.swift:27 | `CADSectionManipulator.init(onBegin:onChange:)` |
| 20 | 3 | `NSImage.lockFocus()` | AppKit/NSImage.swift:237 | the tests |
| 21 | 2 | `CGContext.init(data:width:height:bitsPerComponent:bytesPerRow:space:bitmapInfo:)` | CoreGraphics/Context.swift:15 | the tests |
| 22 | 2 | `getxattr(_:_:_:_:_:_:)` | Darwin/Files.swift:153 | `ProjectFolderIconCoordinator.hasCustomIcon(at:)` |
| 23 | 2 | `NSColor.blended(withFraction:of:)` | AppKit/NSColor.swift:444 | the tests |
| 24 | 1 | `mkfifo(_:_:)` | Darwin/Files.swift:85 | the tests |
| 25 | 1 | `NSAlert.runModal()` | AppKit/Panels.swift:65 | `ProjectQuitSave.showError(_:)` |
| 26 | 1 | `NSApplication.finishLaunching()` | AppKit/NSApplication.swift:164 | the tests |
| 27 | 1 | `NSLayoutManager.ensureLayout(for:)` | AppKit/TextSystem.swift:267 | `ConversationSearch.verticalFraction(of:in:width:font:lineSpacing:)` |
| 28 | 1 | `NSScrollView.reflectScrolledClipView(_:)` | AppKit/Containers.swift:135 | the tests |
| 29 | 1 | `SCNPlane.sources` (vertices of a built-in shape) | SceneKit/SCNParametricGeometry.swift:45 | `CADSceneView.translucentCopy(of:category:visible:)` |
| 30 | 1 | `setxattr(_:_:_:_:_:_:)` | Darwin/Environment.swift:76 | the tests |

By module: AppKit 143, Metal 136, Darwin 85, ImageIO 29, Network 6, SwiftUI 3, CoreGraphics 2, SceneKit 1.

### Reading the list

- **Rows 1, 2, 4 and 18 are doors, not rooms.** 231 tests ask for a Metal device, the list of screens or a titled window before doing anything else. Implementing those three reveals the renderer, layout and event members behind them; it does not make 231 tests pass.
- **`NSScreen.screens` and `MTLCreateSystemDefaultDevice()` have honest headless answers.** On a Mac with no display the first is empty and the second is nil, and LAD's tests then skip themselves (`guard !NSScreen.screens.isEmpty else { throw XCTSkip(…) }`). Returning those until a platform layer is attached would turn about 200 traps into skips and unwrap failures. That is a decision for the lead: it is truthful, but it also hides the two largest entries of this list.
- **The Darwin descriptor layer (rows 3, 5, 7, 13, 16, 17, 22, 24, 30) stops 85 tests,** and its two defects below stop 121 more. Work package 2.2 is the largest single step towards milestone 2.
- **Image encoding and decoding (rows 6, 10, 14, 20, 21) stop 42.** Most are tests that make a PNG to feed to LAD, so they need `CGImageDestination` to write real files.
- **Colour (rows 8, 11, 19, 23) stops 22,** and LAD's viewport palette calls `blended` and the linear conversion on first use, so every viewport test will meet them after the device.

## Failures that are not traps

224 tests: 217 failed, 6 timed out, 1 crashed. Each was assigned a cause from its first error; the assignment is by rule (message and test class), checked by reading the code for each rule.

| Cause | Tests | Class |
| --- | ---: | --- |
| A. `fsync` fails on a directory descriptor | 109 | shim defect |
| B. The test launches a fake agent or a Unix tool | 66 | Windows difference to design for |
| C. A file is "executable" only by its permission bits | 18 | Windows difference to design for |
| E. `FileHandle(fileDescriptor:closeOnDealloc: true)` closes the descriptor | 12 | shim defect |
| D. Creating a symbolic link needs a privilege | 11 | Windows difference to design for |
| I. A path longer than 260 characters | 4 | Windows difference to design for |
| F. A path is recognised by its leading slash | 3 | Windows difference to design for |
| J. `FileManager.replaceItemAt` is not implemented in Foundation | 1 | shim defect |

None of the 224 is in the third class, "can never pass on Windows". The tests that might be (exact pixels from SceneKit, Finder's custom-icon attributes) all stop at a trap first; see the end of this section.

### A. `fsync` fails on a directory descriptor: 109, shim defect

LAD ends every save of a design package by synchronising the folders it wrote:

```swift
let descriptor = open(url.path, O_RDONLY)          // a directory
guard fsync(descriptor) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
```

`WSUDarwin.fsync` is `_commit`, which is `FlushFileBuffers`, which refuses a handle without write access and any directory handle (measured: error 5). The C runtime reports that as `EBADF`, and the save fails with "Bad file descriptor". POSIX `fsync` succeeds on a descriptor opened for reading and on a directory.

- 84 tests show the error itself. The other 25 unwrap `state.projectURL`, or assert that nothing is unsaved, after an autosave; they are assigned here by inference, which the experiment below bears out.
- By test case: `ProjectAutosaveStoreTests` 21, `ProjectPackageTests` 17, `ProjectSaveConflictTests` 10, `AppStateActivityTests` 6, `AppStateSaveConflictTests` 5, and 50 more across 28 cases.
- The fix is a few lines in `Sources/Darwin/Descriptors.swift`: treat a directory, and a handle without write access, as already synchronised. That file is being rewritten by work package 2.2, so it was not edited here. **This is the cheapest large gain on the list.**

What these tests do once `fsync` works was measured with an experiment that is not in the repository; see "Behind `fsync`" below.

### E. `FileHandle(fileDescriptor:closeOnDealloc: true)` closes the descriptor: 12, shim defect

LAD opens a file with `Darwin.open`, wraps the descriptor in a `FileHandle` to own it, and then calls `fstat` on the descriptor:

```swift
let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
guard Darwin.fstat(descriptor, &info) == 0, … else { throw … "must be a regular file with one link" }
```

Foundation on Windows duplicates the Win32 handle and closes the descriptor at once. Measured in a plain Foundation program: `_fstat64` succeeds before the `FileHandle` is made and fails with `EBADF` after. So every such check in LAD fails: "CAD engine design asset must be a regular file with one link and a supported size", "Choose a regular source file, not a directory or device", and the callers that swallow the error (`CADValidatedInputCache.store`, `EngineFailureDiagnostic.read`).

This is the case the descriptor table of work package 2.2 is designed for. One correction to `Docs/darwin-descriptors.md`: it says Foundation "closes the Win32 handle and never the descriptor, leaking a C runtime descriptor slot each time". The measurement says the opposite: the descriptor is closed immediately.

### J. `FileManager.replaceItemAt`: 1, shim defect

Foundation on Windows declares it and its body is `fatalError("replaceItemAt(_:withItemAt:backupItemName:options:) is not yet implemented")`. It needs an implementation in FoundationCompat and a pin in the standard overlay, like the other members Foundation has but does not implement.

### B. The test launches a fake agent or a Unix tool: 66, Windows difference

LAD's agent tests replace Codex and Claude Code with a file named `codex` or `claude` that starts with `#!/bin/sh` or `#!/usr/bin/env python3` and is made executable with `chmod`. LAD refuses it before launching (`executableMissing(".../LAD-FakeCodex-…/codex")`, 35 tests) because `FileManager.isExecutableFile` is false for it (measured for a `#!/bin/sh` file with mode `0o755`), and the tests that get further wait for an agent that never starts (4 time out). One test runs `/usr/bin/unzip`.

By test case: `CodexServiceTests` 29, then 17 other cases with one to four each.

To design for, in work package 2.5 (process launch mapping):

- what `isExecutableFile(atPath:)` answers for a file with a `#!` line and the owner-execute bit;
- how `Process` runs such a file: through the interpreter its first line names, mapped to a Windows program;
- whether a POSIX shell is part of the test environment. The fixtures are real `sh` scripts (`printf '%s\n' … >&2; exit 7`). Without a shell on the machine these 66 cannot pass; with one, and the mapping above, they can. That makes them a decision, not an impossibility.

### C. A file is "executable" only by its permission bits: 18, Windows difference

`CodexExecutableDiscoveryTests` (13) and `ClaudeExecutableDiscoveryTests` (2) build folders that look like installations and expect LAD to find the file with mode `0o755` and skip the one with `0o644`. Three `ExternalAgentServerTests` give LAD a fake Python the same way ("The CAD runtime could not be found"). Windows has no execute bit, and Foundation's `isExecutableFile` goes by the extension. Same design question as B, first bullet; these need no shell.

### D. Creating a symbolic link needs a privilege: 11, Windows difference

`FileManager.createSymbolicLink` fails with Win32 error 1314 unless the user has Developer Mode on or is elevated. These tests make a link to check that LAD refuses to follow it. They pass or fail with the machine's setting, not with the shim. The test environment should state the requirement; work package 2.2's brief already makes its own symbolic-link tests skip when links cannot be made.

### I. A path longer than 260 characters: 4, Windows difference

A design package holds files named by a 64-digit hash two folders down: `<name>.lad\revisions\<uuid>\recipe-<hash>.json` is 123 characters after the package's own name. Measured in a plain Foundation program on a 339-character path: `Data.write`, `Data(contentsOf:)`, `attributesOfItem` and `moveItem` work; **`FileHandle(forWritingTo:)`, `FileHandle(forReadingFrom:)` and `URL.resourceValues(forKeys:)` fail with "The file doesn't exist"**. LAD uses all three in its save path.

The four tests here (two fail, two wait for the save until they time out) have paths of 270 to 309 characters even though the runner keeps its sandbox paths short; one of them tests a file name at the 255-byte limit on purpose. With the first run's longer sandbox paths this cause took 18 tests. Users with a long profile or OneDrive path will meet it. The shim should pin those three members to implementations that take long paths, or the app must be marked long-path aware and the machine set to allow it.

### F. A path is recognised by its leading slash: 3, Windows difference

- `ProjectSaveLocation.directory` accepts a saved folder preference only if `path.hasPrefix("/")`.
- `SourceImport.referencedURLs(in:)` finds paths in a prompt by a leading `/` or `~`; given `"C:/Users/…/Main board.kicad_pcb"` it returns `/Users/…`.

This is the path translation that DESIGN.md gives to work package 2.5: LAD's own code decides what a path looks like, so the shim has to present paths LAD recognises, or these features do not work with Windows paths at all.

### What may never pass

No test that ran to an assertion failed on something Windows cannot do. The candidates are behind traps, and should be reviewed as the traps are implemented:

- **Exact pixels.** The viewport tests (42 test files import SceneKit, 39 import Metal) compare rendered colours and coverage. How many survive a different renderer cannot be told until one exists.
- **Finder metadata.** `ProjectFolderIconTests` writes `com.apple.FinderInfo` with `setxattr` and reads it back; `STEPIndividualExportTests` checks `st_flags & UF_HIDDEN`. Both could be emulated (alternate data streams, the hidden attribute), which is a design choice.
- **The macOS sandbox.** 59 skipped tests need `LAD_RUN_ENGINE_TESTS=1`, the native CAD runtime and `sandbox-exec`. They belong to work packages 2.5 and 2.7.
- **iCloud.** The save-location tests build `Library/Mobile Documents/com~apple~CloudDocs` under a fake home. They pass or fail on path logic alone and need no decision.

## Behind `fsync`

To see what the 109 tests of cause A reach next, the suite was run once more with `fsync` made to succeed on directories. The change was a nine-line pin compiled into the LAD module from a file outside the repository; nothing of it is committed, and the product was rebuilt without it afterwards.

| The 109 tests of cause A, with `fsync` working | Tests |
| --- | ---: |
| pass | 73 |
| trap at `renamex_np(_:_:_:)` | 18 |
| trap at a titled `NSWindow` | 1 |
| fail on a path longer than 260 characters (cause I) | 11 |
| fail because a symbolic link cannot be made (cause D) | 4 |
| fail otherwise | 2 |

In the suite as a whole, 681 passed instead of 615. Six tests that pass today trap at `renamex_np` in that run: they pass now only because the save they start fails quietly before reaching it. So:

- **Fixing `fsync` is worth about 66 passing tests at once.**
- **`renamex_np` then stops 30 tests, not 5,** which puts it third on the work list, after the Metal device and the screens. LAD uses it to put a saved package in place.
- **Long paths then stop 14, not 4.** LAD saves a copy of a package through a temporary folder named `.LAD-copy-<uuid>.lad`, 50 characters by itself.

Two tests did not run in that experiment, because its output folder made the name of their output file too long for `cmd`; the runner now shortens such names.

## Skipped: 88

| Tests | Why |
| ---: | --- |
| 59 | Need LAD's native CAD runtime: `LAD_RUN_ENGINE_TESTS=1`, or `Scripts/setup.sh` |
| 15 | Profiling and one-off tests that need a file named in an environment variable |
| 9 | "Native key-window modifier tests require a foreground application test host" |
| 3 | Need a signed-in Codex |
| 2 | Need Python on the machine |

All skip on a Mac too, under `swift test` without those settings. The nine in the third row skip because `NSRunningApplication.current.bundleURL` is not an `.app`, which the shim now answers truthfully.

## Keeping the run off the desktop

No test was excluded; `Apps\LAD\test-exclusions.txt` is empty. The reasoning:

- **Pointer, keyboard, screen.** Nothing in the shim calls a Win32 input, window, screen-capture or clipboard function, and `WSUPlatform` is empty, so no test can reach one. `CGEvent.post(tap:)` is declared and traps. No test uses the general pasteboard, warps the pointer or hides the cursor. Four tests build scroll-wheel `CGEvent`s in memory and hand them to a view; that touches nothing outside the process.
- **Files.** Each test runs with its own folder as working directory, `TEMP`, `USERPROFILE`, `APPDATA` and `LOCALAPPDATA`, and the folder is deleted afterwards. Before and after the run the script lists the drive root, the profile, Documents, Desktop, Downloads and both AppData folders: nothing new appeared in any of the five full runs made for this report. The sandbox folders themselves hold paths too long for PowerShell to delete; the runner removes them through .NET with the long-path prefix.
- **`UserDefaults.standard`.** Foundation writes it to `%LOCALAPPDATA%\<executable name>.plist` in the real profile whatever the environment says (measured). It does so only on `synchronize()`, which neither LAD nor its tests call, so no file was written. As a guard, each worker runs the tests through its own hard link to the product and the runner deletes that link's preferences file after every test.
- **`/tmp`.** 24 test files write diagnostic images and reports to `/tmp/…` or `/private/tmp/…` by literal path. Foundation reads that as `C:\tmp`, which does not exist, so those writes fail. The runner refuses to start if `C:\tmp`, `C:\private` or `C:\var` exists.
- **Child processes.** Each test is held in a job object that is ended with it. The only programs LAD's tests start are their own fakes and `/usr/bin/…` tools, none of which exists here.

**This will not stay true.** 28 test files put windows on screen (`makeKeyAndOrderFront`) and 22 activate the application. Once the platform layer exists they will open windows on the desktop and take the keyboard focus. Before that lands, the runner needs an off-screen mode from the bridge, or those files go on the exclusion list.

## How the tests were made to compile

The first census in which every dependency built showed 126 errors in 42 test files. It now shows none, with exit code 0 and a linked product of 137 MB.

**Declarations added,** all Apple's API, none shaped to the tests:

- `WSUos` (new module): `OSAllocatedUnfairLock`, complete and working.
- `WSUDarwin`: `setenv` and `unsetenv` (working), `setxattr` (traps), the `UF_` file flags.
- `FoundationCompat`: re-exports `FoundationNetworking` (the tests use `URLSession`) and `Observation`; `NSDictionary(dictionary:)` taking an `NSDictionary`, which Mac source reaches through implicit bridging.
- `WSUCoreGraphics`: `CGEvent` as a record in memory, with `CGEventSource` and the event enumerations. Posting an event traps.
- `WSUMetal`: `MTLDevice.currentAllocatedSize`.
- `WSUAppKit`: `NSRunningApplication`; `NSEvent(cgEvent:)`; `NSView.bitmapImageRepForCachingDisplay(in:)` and `cacheDisplay(in:to:)`; `NSTextView.setMarkedText`; `NSGraphicsContext(bitmapImageRep:)`; `NSRect.fill`, `frame` and `clip`; `RunLoop.Mode.eventTracking`; `NSString` and `NSURL` as `NSPasteboardWriting`; `NSDraggingInfo.namesOfPromisedFilesDropped(atDestination:)`.
- `WSUSceneKit`: `SCNBoundingVolume`; bounding boxes of geometries and nodes (working); `SCNPlane`, `SCNBox`, `SCNSphere` with their measurements and bounds (their vertices trap); `SCNNode.look(at:)`, `localTranslate(by:)`, `convertPosition`, `convertVector` and `presentation` (working); `SCNCamera.projectionTransform` (traps).

**Two changes to the lowering tool,** each with unit tests:

1. **Overrides of `NSObject` category methods.** Four test classes write `override func namesOfPromisedFilesDropped(atDestination:)`. On macOS the overridden declaration is in a category on `NSObject`; a Swift extension member cannot be overridden, so the shim cannot supply it. The tool now treats such an override as what it implicitly is on macOS, an `@objc` method: it blanks `override` and registers the method under its selector. It does so only when the class's superclasses, followed through the module, end at `NSObject` itself, and only for selectors in a table (`ObjCNaming.objectCategorySelectors`, the seven of AppKit's informal dragging-source protocol so far). Under any other framework class the source is left for the compiler, because the shim's class can declare the member properly. The protocol requirement has a default that traps as "unrecognized selector", since on macOS the category declares the method without implementing it.
2. **XCTest discovery.** SwiftPM's generated test list names every test method as an unapplied reference in one array literal per class. That does not type-check for a class that mixes `@MainActor` and non-isolated synchronous tests, which five of LAD's do. With `--xctest-entry-point`, the tool now lists the tests itself, as the Objective-C runtime does on macOS: beside each test case it generates the list of its tests, each a closure of one stated type, and it writes an `XCTMain.swift` that SwiftPM uses in place of its own discovery. Its count and SwiftPM's agree.

The adapter declares the test target only when `WSU_LAD_TESTS=1`, which `test-lad.ps1` sets, so `build-lad.ps1` works unchanged in a checkout where the tests were never lowered.

## Things found on the way

- **`#sourceLocation` warnings.** Every lowered file names its original in `#sourceLocation`, and the compiler warns that two paths share a `#fileID`: once per file, in every compile job. For the tests that was 1.4 million warnings and a 700 MB log; the app's own build log is 110 MB for the same reason. The test target now passes `-suppress-warnings`. A fix in `objc-lower` would be to give the lowered file a different base name from its original.
- **Trap messages name the member without its type** (`screens`, `init(_:)`), because `unimplemented()` uses `#function`. The summary script reads the type from the shim's source at the file and line in the message. That works, and it would be simpler if the message carried the type.
- **`swift test` cannot run this suite,** for two reasons that the scripts work around: one trap ends the whole run, and SwiftPM's generated test list does not compile for LAD (previous section).
- **SwiftPM's test product has no `.exe` extension** on Windows (`LADPackageTests.xctest`), so neither PowerShell nor `cmd` will start it; the runner starts it through hard links named `.exe`.
