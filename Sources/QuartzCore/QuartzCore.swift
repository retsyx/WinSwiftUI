// WSUQuartzCore: stands in for Apple's QuartzCore (Core Animation).
// Owner: work package 1.5B.
//
// Files:
//   QuartzCore.swift     this file: the re-exports and CACurrentMediaTime
//   CALayer.swift        CALayer
//   CAShapeLayer.swift   CAShapeLayer
//   CAMetalLayer.swift   CAMetalLayer, CAMetalDrawable
//   CATransaction.swift  CATransaction
//   CATransform3D.swift  CATransform3D and its functions
//
// Apple's QuartzCore makes Metal visible to its importers, because
// CAMetalLayer is declared in terms of Metal's types. So does this module.

@_exported import Foundation
@_exported import WSUCoreGraphics
@_exported import WSUMetal

/// The current absolute time in seconds, from a clock that never goes
/// backwards. Only differences between two readings are meaningful.
public func CACurrentMediaTime() -> TimeInterval {
    TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
}
