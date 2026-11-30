// Cameras and lights: the objects a node carries besides geometry.

import ShimSupport

/// Which dimension of the viewport a camera's field of view or orthographic
/// scale measures.
public enum SCNCameraProjectionDirection: Int, Sendable {
    case vertical = 0
    case horizontal = 1
}

/// The optics of a point of view. A camera looks along the negative Z axis of
/// the node that carries it.
///
/// How the properties become a projection matrix, and the conventions that
/// matrix follows, are set out in SCNProjection.swift.
open class SCNCamera: NSObject, NSCopying {
    public override init() {
        super.init()
    }

    open var name: String?

    // MARK: Field of view

    private var storedFieldOfView: CGFloat = 60
    private var storedFocalLength: CGFloat = 50
    private var storedSensorHeight: CGFloat = 24

    /// The angle of view in degrees, measured along `projectionDirection`.
    /// Setting it changes `focalLength` to match through `sensorHeight`.
    ///
    /// The defaults (60 degrees, 50 mm, 24 mm) are Apple's and do not agree
    /// with each other; the three are tied together only from the first
    /// assignment to one of them.
    open var fieldOfView: CGFloat {
        get { storedFieldOfView }
        set {
            storedFieldOfView = newValue
            storedFocalLength = storedSensorHeight / (2 * CGFloat(tan(Double(newValue) * .pi / 360)))
        }
    }

    /// The focal length in millimetres. Setting it changes `fieldOfView`:
    /// the angle a sensor `sensorHeight` high sees through a lens this long.
    open var focalLength: CGFloat {
        get { storedFocalLength }
        set {
            storedFocalLength = newValue
            storedFieldOfView = Self.fieldOfView(sensorHeight: storedSensorHeight, focalLength: newValue)
        }
    }

    /// The height of the sensor in millimetres. Setting it keeps the focal
    /// length and changes `fieldOfView`, as changing a camera body behind the
    /// same lens does. (Apple does not say which of the two follows; this is
    /// a choice.) The sensor measures along `projectionDirection`.
    open var sensorHeight: CGFloat {
        get { storedSensorHeight }
        set {
            storedSensorHeight = newValue
            storedFieldOfView = Self.fieldOfView(sensorHeight: newValue, focalLength: storedFocalLength)
        }
    }

    private static func fieldOfView(sensorHeight: CGFloat, focalLength: CGFloat) -> CGFloat {
        CGFloat(2 * atan(Double(sensorHeight) / (2 * Double(focalLength))) * 180 / .pi)
    }

    open var projectionDirection: SCNCameraProjectionDirection = .vertical

    /// The distance to the near clipping plane.
    open var zNear: Double = 1

    /// The distance to the far clipping plane.
    open var zFar: Double = 100

    /// Whether the clipping planes are fitted to the scene for each frame.
    open var automaticallyAdjustsZRange: Bool = false

    open var usesOrthographicProjection: Bool = false

    /// Half the extent of an orthographic view along `projectionDirection`,
    /// in scene units.
    open var orthographicScale: Double = 1

    /// Whether the camera renders in high dynamic range and then tone-maps.
    open var wantsHDR: Bool = false

    /// A correction to the exposure, in stops.
    open var exposureOffset: CGFloat = 0

    /// The nodes the camera shows: those whose category shares a bit with it.
    open var categoryBitMask: Int = -1

    // MARK: Projection

    /// A projection assigned through `projectionTransform`.
    private var assignedProjection: SCNMatrix4?

    /// The matrix that projects the camera's view onto a square viewport.
    /// Assigning one replaces the projection that the other properties give,
    /// for every viewport, from then on: Apple documents no way back, so the
    /// assigned matrix stays in force whatever else is changed.
    open var projectionTransform: SCNMatrix4 {
        get { SCNMatrix4(_projection(aspectRatio: 1, zNear: zNear, zFar: zFar)) }
        set { assignedProjection = newValue }
    }

    /// The matrix that projects the camera's view onto a viewport of a size.
    /// A size without area is taken as square.
    open func projectionTransform(withViewportSize viewportSize: CGSize) -> SCNMatrix4 {
        SCNMatrix4(_projection(aspectRatio: SceneProjection.aspectRatio(of: viewportSize), zNear: zNear, zFar: zFar))
    }

    /// The camera's projection for a viewport of a width-to-height ratio,
    /// with clipping planes at the given distances; or the assigned
    /// projection, which ignores both. The conventions are those of
    /// SCNProjection.swift: OpenGL's clip space, depth from -1 at the near
    /// plane to 1 at the far plane.
    func _projection(aspectRatio: Double, zNear: Double, zFar: Double) -> simd_double4x4 {
        if let assignedProjection { return simd_double4x4(assignedProjection) }
        let direction = projectionDirection
        if usesOrthographicProjection {
            return SceneProjection.orthographic(scale: orthographicScale, direction: direction, aspectRatio: aspectRatio,
                                                zNear: zNear, zFar: zFar)
        }
        return SceneProjection.perspective(fieldOfView: Double(fieldOfView), direction: direction,
                                           aspectRatio: aspectRatio, zNear: zNear, zFar: zFar)
    }

    /// Whether the camera's projection is one the app assigned.
    var _hasAssignedProjection: Bool { assignedProjection != nil }

    /// A camera with the same settings. A subclass must override this to
    /// create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNCamera.self else {
            unimplemented("SCNCamera.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNCamera()
        copy.name = name
        copy.storedFieldOfView = storedFieldOfView
        copy.storedFocalLength = storedFocalLength
        copy.storedSensorHeight = storedSensorHeight
        copy.assignedProjection = assignedProjection
        copy.projectionDirection = projectionDirection
        copy.zNear = zNear
        copy.zFar = zFar
        copy.automaticallyAdjustsZRange = automaticallyAdjustsZRange
        copy.usesOrthographicProjection = usesOrthographicProjection
        copy.orthographicScale = orthographicScale
        copy.wantsHDR = wantsHDR
        copy.exposureOffset = exposureOffset
        copy.categoryBitMask = categoryBitMask
        return copy
    }
}

/// A source of light. A directional or spot light shines along the negative
/// Z axis of the node that carries it.
open class SCNLight: NSObject, NSCopying {
    /// The shape of a light's illumination.
    public struct LightType: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        /// Lights every surface equally from all directions.
        public static let ambient = LightType("ambient")
        /// Shines from a point in all directions.
        public static let omni = LightType("omni")
        /// Shines in one direction everywhere.
        public static let directional = LightType("directional")
        /// Shines from a point within a cone.
        public static let spot = LightType("spot")
        public static let IES = LightType("ies")
        public static let probe = LightType("probe")
        public static let area = LightType("area")
    }

    public override init() {
        super.init()
    }

    open var name: String?

    open var type: LightType = .omni

    /// The colour of the light: an NSColor or a CGColor. The default is white.
    open var color: Any = CGColor.white

    /// The colour temperature in kelvin, which tints `color`. 6500 is neutral.
    open var temperature: CGFloat = 6500

    /// The brightness in lumens. 1000 is the brightness of a neutral scene.
    open var intensity: CGFloat = 1000

    open var castsShadow: Bool = false

    /// The nodes the light shines on: those whose category shares a bit with it.
    open var categoryBitMask: Int = -1

    /// The distance at which a point light starts to fade.
    open var attenuationStartDistance: CGFloat = 0
    /// The distance at which a point light has faded out; 0 for no fading.
    open var attenuationEndDistance: CGFloat = 0
    open var attenuationFalloffExponent: CGFloat = 2

    /// The angle in degrees within which a spot light is at full strength.
    open var spotInnerAngle: CGFloat = 0
    /// The angle in degrees at which a spot light fades out.
    open var spotOuterAngle: CGFloat = 45

    /// A light with the same settings. A subclass must override this to
    /// create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard Swift.type(of: self) == SCNLight.self else {
            unimplemented("SCNLight.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNLight()
        copy.name = name
        copy.type = type
        copy.color = color
        copy.temperature = temperature
        copy.intensity = intensity
        copy.castsShadow = castsShadow
        copy.categoryBitMask = categoryBitMask
        copy.attenuationStartDistance = attenuationStartDistance
        copy.attenuationEndDistance = attenuationEndDistance
        copy.attenuationFalloffExponent = attenuationFalloffExponent
        copy.spotInnerAngle = spotInnerAngle
        copy.spotOuterAngle = spotOuterAngle
        return copy
    }
}
