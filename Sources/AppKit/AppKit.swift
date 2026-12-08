// WSUAppKit: stands in for Apple's AppKit.
// Owner: work package 1.5C.
//
// The module is split into files by area. This file holds only what Apple's
// AppKit re-exports, so that an app file with nothing but `import AppKit`
// sees Foundation, Core Graphics and Core Animation as it does on macOS.
//
// Conventions used throughout the module:
//
// - Classes that Apple marks `NS_SWIFT_UI_ACTOR` are `@preconcurrency
//   @MainActor`. Apple's are imported from Objective-C, which makes their
//   isolation "preconcurrency": in Swift 5 mode a violation is a warning, not
//   an error. Mac code relies on that, so a plain `@MainActor` here would
//   reject code that compiles on macOS.
// - Bookkeeping (the view tree, frames, coordinate conversion, stored
//   settings) is implemented. Whatever needs the platform, a renderer, text
//   layout or an event loop calls `unimplemented()`.
// - Optional requirements of Apple's delegate protocols are ordinary
//   requirements with a default implementation in a protocol extension.

@_exported import FoundationCompat
@_exported import WSUCoreGraphics
@_exported import WSUQuartzCore
// As a Mac's AppKit carries ApplicationServices, which carries both.
@_exported import WSUImageIO
@_exported import WSUCoreText
