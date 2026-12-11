// Modules that an app sees through `import Foundation` on macOS and that
// Windows Foundation keeps apart. FoundationCompat.swift holds the first set
// of re-exports; this file adds to it.

// Apple's Foundation holds the URL loading system: `URLSession`, `URLRequest`,
// `HTTPURLResponse` and the rest. On Windows those live in a module of their
// own, and Foundation leaves behind unavailable stand-ins that say so.
@_exported import FoundationNetworking

// Mac source that imports only Foundation can name `withObservationTracking`
// and the `@Observable` macro without importing Observation.
@_exported import Observation

// Apple's Foundation holds `XMLParser`, `XMLDocument` and the rest of its XML
// support. On Windows they live in a module of their own.
@_exported import FoundationXML
