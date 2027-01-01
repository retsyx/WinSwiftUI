# Toolchain probe

What the stock Swift toolchain on Windows accepts, measured on 2026-11-29 with Swift 6.4.3 (`x86_64-unknown-windows-msvc`), Swift 5 language mode. Each line was checked by compiling a probe, and where it says "runs", by running it.

## Works as on macOS

| Construct | Result |
| --- | --- |
| `"x" as NSString`, `(path as NSString).expandingTildeInPath` | Compiles and runs |
| `value as? NSNumber` from `Any`, `data as NSData`, `url as NSURL`, `dict as NSDictionary` | Compiles and runs |
| `@Observable`, `@ObservationIgnored`, `withObservationTracking` | Compiles and runs |
| Parameter packs in a result builder (`buildBlock<each C>`) | Compiles and runs |
| `Synchronization.Mutex`, `_getSuperclass` | Compile |
| A SwiftPM target named `Darwin` | Builds |

## Missing or different

| Construct | Result | Consequence |
| --- | --- | --- |
| `@objc` | Error: "Objective-C interoperability is disabled" | Lowering tool |
| `#selector` | Error: "'#selector' can only be used with the Objective-C runtime" | Lowering tool |
| `import CoreFoundation` | Error: no such module | The shim provides a `CoreFoundation` module. CF types alias their `NS` counterparts so `as CFData` reduces to the working `as NSData`. |
| `FileHandle.fileDescriptor` | Error: unavailable in Windows | Supplied through the standard overlay |
| `autoreleasepool` | Not found | Supplied by the `ObjectiveC` shim |
| `DispatchSource.makeFileSystemObjectSource` | No such member | Supplied by `FoundationCompat` |
| `Selector`, `NSFileCoordinator`, `NSItemProvider`, `NSKeyValueObservation`, `NSHashTable`, `NSMapTable`, `UndoManager`, `CGVector`, `CGAffineTransform` | Not in Foundation | Supplied by the shim modules |
| `URLSession` | Not in `Foundation`; lives in `FoundationNetworking` | LAD does not use it |
| An `async` function with a SIMD value beyond its fourth argument slot (a `simd_float4x4` takes four; `self` is not counted) | Crashes when called (0xC0000005), with and without optimization; four slots or fewer, an `Optional` of the value, or returning it are right. Measured with Swift 6.4.3+Asserts and no shim | None possible in the shim: a defect of the compiler |

Present in Foundation, contrary to first guesses: `NSCache`, `NSCondition`, `Host`, `NSAffineTransform`, `NSValue`, `NSRegularExpression`, `ISO8601DateFormatter`, `Process`, `Pipe`.

## Name clashes

- `import Foundation` exposes the C runtime's `close`, `read`, `write`, `stat` and `O_RDONLY`. A shim `Darwin` module that declares the same names makes unqualified uses ambiguous ("ambiguous use of 'stat'").
- A declaration **inside the app's own module** wins over every imported one, with no ambiguity. Verified for types, functions, constants, and extension members on Foundation types (`FileHandle.fileDescriptor`, `FileHandle.init(fileDescriptor:closeOnDealloc:)`).
- So the standard overlay, compiled into each app module, pins each clashing name to the shim's implementation. This is the mechanism DESIGN.md section 5.2 describes.

## Apple-named modules and `canImport`

- A module really named `Darwin` in the build makes `#if canImport(Darwin)` true inside every other package. swift-syntax then fails to compile ("module 'Darwin' has no member named 'memcmp'"). The same would happen for `AppKit`, `Combine`, `CryptoKit`, `ObjectiveC` and the rest.
- With the shim built as `WSUDarwin` and the app compiled with `-module-alias Darwin=WSUDarwin`: the app's `import Darwin`, `canImport(Darwin)` and qualified `Darwin.kill(...)` all resolve to the shim, and a third-party target in the same build sees `canImport(Darwin)` as false. Verified by running a probe.
- Under an alias, source must use the alias: `WSUDarwin.close` in app code is an error ("cannot refer to module as 'WSUDarwin' because it has been aliased").
- `Foundation` cannot be aliased to a shim that imports the real Foundation: "circular dependency between modules 'Foundation' and 'Foundation'".
- A Swift module that re-exports Foundation and declares a type of the same name (`Process`) shadows Foundation's for its importers where the name is called (`Process()`), but not where it is written as a type (`let p: Process`) in a file that also imports Foundation: there it is ambiguous. Found by package 2.5; the standard overlay therefore has `typealias Process = FoundationCompat.Process`, which an app module's own name always wins. Shadowing does not hold at all for members with identical signatures, nor against the C runtime's names; those need in-module pins.
- A module that re-exports the C runtime makes even qualified references ambiguous, so `WSUDarwin` must not re-export it.

## Lowering design check

A probe modelled the code the lowering tool will generate and ran correctly:

- Method implementations registered as `@MainActor` closures compile whether the target method is main-actor isolated or not.
- The runtime stores them as plain closures through `unsafeBitCast` and calls them; results were correct.
- An extension in the same file reaches `private` methods.
- Arguments pass as `[Any?]` and are typed by a generic subscript, so the tool does not have to spell parameter types.

## Build notes

- Tool shells do not see the toolchain on PATH. Dot-source `Scripts/env.ps1`.
- `swift build` reports an I/O error for the `.build\debug` link and still succeeds. Find binaries with `swift build --show-bin-path`.
- The default build backend stops at the first failed batch of files, so a module with errors in many files shows only a few of them. `--build-system native -Xswiftc -continue-building-after-errors` reports them all; `Scripts/app.ps1` uses it. The native backend is deprecated, so this will need replacing eventually.
- PowerShell's `Set-Content -Encoding utf8` writes a byte-order mark, which makes SwiftPM reject a manifest.
