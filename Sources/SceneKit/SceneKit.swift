// WSUSceneKit: stands in for Apple's SceneKit.
//
// The scene graph works: nodes, transforms, geometry descriptions, materials,
// cameras, lights and transactions are plain objects with real bookkeeping.
// So does everything that needs no GPU: cameras' projections, the renderer's
// projection and frustum queries, hit testing on the CPU, and the built-in
// shapes' vertices. Rendering and resource preparation trap with their names
// until the renderer exists (DESIGN.md section 6.4).
// Owners: work packages 1.5B (scene graph) and 4.2 (geometry and queries).
//
// Files:
//   SceneKit.swift        this file: re-exports and constants
//   SceneKitTypes.swift   SCNVector3, SCNVector4, SCNMatrix4 and their conversions
//   SCNNode.swift         SCNNode
//   SCNGeometry.swift     SCNGeometrySource, SCNGeometryElement, SCNGeometry
//   SCNGeometryData.swift reading sources and elements; what queries derive from them
//   SCNMaterial.swift     SCNMaterialProperty, SCNMaterial, SCNShadable
//   SCNCamera.swift       SCNCamera, SCNLight
//   SCNProjection.swift   projection conventions and arithmetic; a frame's point of view
//   SCNScene.swift        SCNScene
//   SCNRenderer.swift     SCNSceneRenderer, SCNRenderer, SCNNodeRendererDelegate, SCNHitTestResult
//   SCNHitTesting.swift   hit-test options, the triangle hierarchy, the search
//   SCNTransaction.swift  SCNTransaction
//   SCNParametricGeometry.swift  SCNBoundingVolume, SCNPlane, SCNBox, SCNSphere
//
// On macOS `import SceneKit` also makes AppKit, QuartzCore, Metal and simd
// visible, and so does this module.

@_exported import Foundation
@_exported import WSUAppKit
@_exported import WSUCoreGraphics
@_exported import WSUMetal
@_exported import WSUQuartzCore
@_exported import WSUsimd

// MARK: Keys of the arguments a node renderer delegate receives

/// The node's transform to world space, as an NSValue of an SCNMatrix4.
public let SCNModelTransform: String = "kModelTransform"
/// The camera's transform from world space to view space, as an NSValue of an SCNMatrix4.
public let SCNViewTransform: String = "kViewTransform"
/// The camera's projection, as an NSValue of an SCNMatrix4.
public let SCNProjectionTransform: String = "kProjectionTransform"
/// The transform for normals to view space, as an NSValue of an SCNMatrix4.
public let SCNNormalTransform: String = "kNormalTransform"
/// The model and view transforms combined, as an NSValue of an SCNMatrix4.
public let SCNModelViewTransform: String = "kModelViewTransform"
/// The model, view and projection transforms combined, as an NSValue of an SCNMatrix4.
public let SCNModelViewProjectionTransform: String = "kModelViewProjectionTransform"
