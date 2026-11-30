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

Present in Foundation, contrary to first guesses: `NSCache`, `NSCondition`, `Host`, `NSAffineTransform`, `NSValue`, `NSRegularExpression`, `ISO8601DateFormatter`, `Process`, `Pipe`.

## Name clashes

- `import Foundation` exposes the C runtime's `close`, `read`, `write`, `stat` and `O_RDONLY`. A shim `Darwin` module that declares the same names makes unqualified uses ambiguous ("ambiguous use of 'stat'").
- A declaration **inside the app's own module** wins over every imported one, with no ambiguity. Verified for types, functions, constants, and extension members on Foundation types (`FileHandle.fileDescriptor`, `FileHandle.init(fileDescriptor:closeOnDealloc:)`).
- So the standard overlay, compiled into each app module, pins each clashing name to the shim's implementation. This is the mechanism DESIGN.md section 5.2 describes.

## Lowering design check

A probe modelled the code the lowering tool will generate and ran correctly:

- Method implementations registered as `@MainActor` closures compile whether the target method is main-actor isolated or not.
- The runtime stores them as plain closures through `unsafeBitCast` and calls them; results were correct.
- An extension in the same file reaches `private` methods.
- Arguments pass as `[Any?]` and are typed by a generic subscript, so the tool does not have to spell parameter types.

## Build notes

- Tool shells do not see the toolchain on PATH. Dot-source `Scripts/env.ps1`.
- `swift build` reports an I/O error for the `.build\debug` link and still succeeds. Find binaries with `swift build --show-bin-path`.
