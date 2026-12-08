// FoundationCompat: Foundation API that Apple's Foundation has and Windows
// Foundation lacks. It re-exports Foundation and the language-runtime shims
// that Apple's Foundation re-exports, so `import Foundation` plus the prelude
// import of this module gives an app what it would see on macOS.
//
// What is here, one file each:
// - Selectors.swift: `NSSelectorFromString`, `responds(to:)`, `perform(_:)`.
// - NotificationObservers.swift: selector-based `NotificationCenter` observers.
// - KeyValueObserving.swift: `observe(_:options:changeHandler:)` and its token.
// - NSItemProvider.swift, NSHashTable.swift (with NSMapTable),
//   NSFileCoordinator.swift: the classes of those names.
// - FileSystemObjectSource.swift: `DispatchSource.makeFileSystemObjectSource`.
// - FileHandleDescriptor.swift: `FileHandle.fileDescriptor`.
// - NSStringPaths.swift: `NSString.abbreviatingWithTildeInPath`.
// - PathForm.swift: what the standard overlay's pins of path-giving members
//   forward to, so that an app gets absolute paths as `/C:/...`
//   (Docs/path-form.md).
// - UndoManager.swift: `UndoManager`.
// - Markdown.swift, PresentationIntent.swift: `AttributedString(markdown:)`
//   and the attributes it gives, parsed by Apple's swift-cmark.
// - ListFormatter.swift: `ListFormatter`.
//
// A member Foundation already has under the same signature cannot be replaced
// from here; the standard overlay pins those inside the app module and
// forwards to a function of this module whose name starts with `_wsu`.
// Owner: work package 1.5A. This file is the cross-module spine; expand freely.

@_exported import Foundation
// Apple's Foundation re-exports Combine: a file that imports only Foundation
// can name `ObservableObject`, `Published` and `AnyCancellable`.
@_exported import WSUCombine
@_exported import WSUCoreFoundation
@_exported import WSUDarwin
@_exported import WSUObjectiveC
