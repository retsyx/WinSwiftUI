// WSUSwiftUI: stands in for Apple's SwiftUI.
//
// The public declarations follow Apple's API. Underneath them is a thin
// skeleton for a retained tree of nodes:
//
// - A composite view describes itself through `body`. A primitive view has
//   `Body == Never` and conforms to the internal `_PrimitiveView`, whose one
//   requirement builds or updates the view's `_ViewNode`.
// - Every modifier method wraps the view in `ModifiedContent` with an internal
//   `_PrimitiveModifier` struct that only stores the method's arguments.
// - State wrappers hold a reference box that the runtime points at storage
//   owned by the view's node.
//
// Pure data is implemented. Whatever needs the node tree or the platform
// traps, naming itself. The files are grouped by area in subdirectories.

// A file with only `import SwiftUI` sees these modules on macOS too.
@_exported import FoundationCompat
@_exported import Observation
@_exported import WSUAppKit
@_exported import WSUCombine
@_exported import WSUCoreGraphics
@_exported import WSUUniformTypeIdentifiers
