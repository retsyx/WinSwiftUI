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
open class SCNCamera: NSObject, NSCopying {
    public override init() {
        super.init()
    }

    open var name: String?

    /// The angle of view in degrees, measured along `projectionDirection`.
    open var fieldOfView: CGFloat = 60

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

    /// The matrix that projects the camera's view onto a square viewport.
    /// Assigning one replaces the projection that the other properties give.
    open var projectionTransform: SCNMatrix4 {
        get { unimplemented() }
        set { unimplemented() }
    }

    /// The matrix that projects the camera's view onto a viewport of a size.
    open func projectionTransform(withViewportSize viewportSize: CGSize) -> SCNMatrix4 {
        unimplemented()
    }

    /// A camera with the same settings. A subclass must override this to
    /// create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNCamera.self else {
            unimplemented("SCNCamera.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNCamera()
        copy.name = name
        copy.fieldOfView = fieldOfView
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
