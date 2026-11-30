// WSUMetal: stands in for Apple's Metal.
//
// This phase declares the object model: protocols for the objects a device
// vends, descriptor classes that are plain data, and the enumerations, option
// sets and structures they use. No protocol has a conforming type yet; the
// Direct3D 11 backend supplies them (DESIGN.md section 6.4).
// Owner: work package 1.5B.
//
// Files:
//   Metal.swift        this file: the re-export and the device entry point
//   Types.swift        enumerations, option sets and structures
//   Descriptors.swift  descriptor classes
//   Protocols.swift    MTLDevice and the objects it vends

@_exported import Foundation
import ShimSupport

/// The device Metal recommends for this system, or nil when the system has
/// none that Metal supports.
public func MTLCreateSystemDefaultDevice() -> (any MTLDevice)? {
    unimplemented()
}
