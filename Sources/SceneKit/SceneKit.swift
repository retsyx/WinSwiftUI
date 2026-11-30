// WSUSceneKit: stands in for Apple's SceneKit.
//
// This phase declares the scene graph and the renderer's interface. The scene
// graph itself works: nodes, transforms, geometry descriptions, materials,
// cameras, lights and transactions are plain objects with real bookkeeping.
// Rendering, resource preparation and hit testing trap with their names until
// the renderer exists (DESIGN.md section 6.4).
// Owner: work package 1.5B.
//
// Files:
//   SceneKit.swift        this file: re-exports and constants
//   SceneKitTypes.swift   SCNVector3, SCNVector4, SCNMatrix4 and their conversions
//   SCNNode.swift         SCNNode
//   SCNGeometry.swift     SCNGeometrySource, SCNGeometryElement, SCNGeometry
//   SCNMaterial.swift     SCNMaterialProperty, SCNMaterial, SCNShadable
//   SCNCamera.swift       SCNCamera, SCNLight
//   SCNScene.swift        SCNScene
//   SCNRenderer.swift     SCNSceneRenderer, SCNRenderer, SCNNodeRendererDelegate, hit testing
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
