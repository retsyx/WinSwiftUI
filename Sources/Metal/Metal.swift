// WSUMetal: stands in for Apple's Metal.
//
// The object model (protocols, descriptors, enumerations) is Apple's; the
// objects behind it are Direct3D 11's, in `Direct3D/`. The design is
// Docs/renderer-architecture.md, "Metal over Direct3D 11".
//
// Files:
//   Metal.swift        this file: the re-export and the device entry point
//   Types.swift        enumerations, option sets and structures
//   Descriptors.swift  descriptor classes
//   Protocols.swift    MTLDevice and the objects it vends
//   DeviceDefaults.swift  trapping defaults for requirements added later
//   Direct3D/          the implementation over Direct3D 11

@_exported import Foundation
import ShimSupport

/// The device Metal recommends for this system, or nil when the system has
/// none that Metal supports.
///
/// One Direct3D 11 device per process, made on first use: the default
/// hardware adapter, or the software rasterizer (WARP) when there is none or
/// the environment variable `WSU_METAL_DEVICE` is `warp`. Every call returns
/// the same object.
public func MTLCreateSystemDefaultDevice() -> (any MTLDevice)? {
    Direct3DDevice.shared
}
