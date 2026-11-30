// FoundationCompat: Foundation API that Apple's Foundation has and Windows
// Foundation lacks. It re-exports Foundation and the language-runtime shims
// that Apple's Foundation re-exports, so `import Foundation` plus the prelude
// import of this module gives an app what it would see on macOS.
// Owner: work package 1.5A. This file is the cross-module spine; expand freely.

@_exported import Foundation
@_exported import WSUCoreFoundation
@_exported import WSUDarwin
@_exported import WSUObjectiveC

/// A lazily provided item for drag and drop or pasteboard transfer.
open class NSItemProvider: NSObject {}

/// The token returned by a key-value observation; observation stops when it
/// is invalidated or released.
public final class NSKeyValueObservation: NSObject {}
