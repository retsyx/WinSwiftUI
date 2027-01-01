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
open class SCNCamera: NSObject, NSCopying, SceneObject {
    struct Values {
        var fieldOfView: CGFloat = 60
        var focalLength: CGFloat = 50
        var sensorHeight: CGFloat = 24
        var projectionDirection: SCNCameraProjectionDirection = .vertical
        var zNear: Double = 1
        var zFar: Double = 100
        var automaticallyAdjustsZRange: Bool = false
        var usesOrthographicProjection: Bool = false
        var orthographicScale: Double = 1
        var wantsHDR: Bool = false
        var exposureOffset: CGFloat = 0
        var categoryBitMask: Int = -1
        /// A projection assigned through `projectionTransform`.
        var assignedProjection: SCNMatrix4?

        /// The camera's projection for a viewport of a width-to-height ratio,
        /// with clipping planes at the given distances; or the assigned
        /// projection, which ignores both. The conventions are those of
        /// SCNProjection.swift: OpenGL's clip space, depth from -1 at the near
        /// plane to 1 at the far plane.
        func projection(aspectRatio: Double, zNear: Double, zFar: Double) -> simd_double4x4 {
            if let assignedProjection { return simd_double4x4(assignedProjection) }
            if usesOrthographicProjection {
                return SceneProjection.orthographic(scale: orthographicScale, direction: projectionDirection,
                                                    aspectRatio: aspectRatio, zNear: zNear, zFar: zFar)
            }
            return SceneProjection.perspective(fieldOfView: Double(fieldOfView), direction: projectionDirection,
                                               aspectRatio: aspectRatio, zNear: zNear, zFar: zFar)
        }
    }

    final var _state = SceneValues(Values())

    public override init() {
        super.init()
    }

    open var name: String?

    // MARK: Field of view

    /// The angle of view in degrees, measured along `projectionDirection`.
    /// Setting it changes `focalLength` to match through `sensorHeight`.
    ///
    /// The defaults (60 degrees, 50 mm, 24 mm) are Apple's and do not agree
    /// with each other; the three are tied together only from the first
    /// assignment to one of them.
    open var fieldOfView: CGFloat {
        get { _state.current.fieldOfView }
        set {
            _change {
                $0.fieldOfView = newValue
                $0.focalLength = $0.sensorHeight / (2 * CGFloat(tan(Double(newValue) * .pi / 360)))
            }
        }
    }

    /// The focal length in millimetres. Setting it changes `fieldOfView`:
    /// the angle a sensor `sensorHeight` high sees through a lens this long.
    open var focalLength: CGFloat {
        get { _state.current.focalLength }
        set {
            _change {
                $0.focalLength = newValue
                $0.fieldOfView = Self.fieldOfView(sensorHeight: $0.sensorHeight, focalLength: newValue)
            }
        }
    }

    /// The height of the sensor in millimetres. Setting it keeps the focal
    /// length and changes `fieldOfView`, as changing a camera body behind the
    /// same lens does. (Apple does not say which of the two follows; this is
    /// a choice.) The sensor measures along `projectionDirection`.
    open var sensorHeight: CGFloat {
        get { _state.current.sensorHeight }
        set {
            _change {
                $0.sensorHeight = newValue
                $0.fieldOfView = Self.fieldOfView(sensorHeight: newValue, focalLength: $0.focalLength)
            }
        }
    }

    private static func fieldOfView(sensorHeight: CGFloat, focalLength: CGFloat) -> CGFloat {
        CGFloat(2 * atan(Double(sensorHeight) / (2 * Double(focalLength))) * 180 / .pi)
    }

    open var projectionDirection: SCNCameraProjectionDirection {
        get { _state.current.projectionDirection }
        set { _change { $0.projectionDirection = newValue } }
    }

    /// The distance to the near clipping plane.
    open var zNear: Double {
        get { _state.current.zNear }
        set { _change { $0.zNear = newValue } }
    }

    /// The distance to the far clipping plane.
    open var zFar: Double {
        get { _state.current.zFar }
        set { _change { $0.zFar = newValue } }
    }

    /// Whether the clipping planes are fitted to the scene for each frame.
    open var automaticallyAdjustsZRange: Bool {
        get { _state.current.automaticallyAdjustsZRange }
        set { _change { $0.automaticallyAdjustsZRange = newValue } }
    }

    open var usesOrthographicProjection: Bool {
        get { _state.current.usesOrthographicProjection }
        set { _change { $0.usesOrthographicProjection = newValue } }
    }

    /// Half the extent of an orthographic view along `projectionDirection`,
    /// in scene units.
    open var orthographicScale: Double {
        get { _state.current.orthographicScale }
        set { _change { $0.orthographicScale = newValue } }
    }

    /// Whether the camera renders in high dynamic range and then tone-maps.
    open var wantsHDR: Bool {
        get { _state.current.wantsHDR }
        set { _change { $0.wantsHDR = newValue } }
    }

    /// A correction to the exposure, in stops.
    open var exposureOffset: CGFloat {
        get { _state.current.exposureOffset }
        set { _change { $0.exposureOffset = newValue } }
    }

    /// The nodes the camera shows: those whose category shares a bit with it.
    open var categoryBitMask: Int {
        get { _state.current.categoryBitMask }
        set { _change { $0.categoryBitMask = newValue } }
    }

    // MARK: Projection

    /// The matrix that projects the camera's view onto a square viewport.
    /// Assigning one replaces the projection that the other properties give,
    /// for every viewport, from then on: Apple documents no way back, so the
    /// assigned matrix stays in force whatever else is changed.
    open var projectionTransform: SCNMatrix4 {
        get { SCNMatrix4(_state.current.projection(aspectRatio: 1, zNear: zNear, zFar: zFar)) }
        set { _change { $0.assignedProjection = newValue } }
    }

    /// The matrix that projects the camera's view onto a viewport of a size.
    /// A size without area is taken as square.
    open func projectionTransform(withViewportSize viewportSize: CGSize) -> SCNMatrix4 {
        SCNMatrix4(_state.current.projection(aspectRatio: SceneProjection.aspectRatio(of: viewportSize), zNear: zNear, zFar: zFar))
    }

    /// A camera with the same settings. A subclass must override this to
    /// create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNCamera.self else {
            unimplemented("SCNCamera.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNCamera()
        copy.name = name
        let values = _state.current
        copy._change { $0 = values }
        return copy
    }
}

/// A source of light. A directional or spot light shines along the negative
/// Z axis of the node that carries it.
open class SCNLight: NSObject, NSCopying, SceneObject {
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

    struct Values {
        var type: LightType = .omni
        var color: Any = CGColor.white
        var temperature: CGFloat = 6500
        var intensity: CGFloat = 1000
        var castsShadow: Bool = false
        var categoryBitMask: Int = -1
        var attenuationStartDistance: CGFloat = 0
        var attenuationEndDistance: CGFloat = 0
        var attenuationFalloffExponent: CGFloat = 2
        var spotInnerAngle: CGFloat = 0
        var spotOuterAngle: CGFloat = 45
    }

    final var _state = SceneValues(Values())

    public override init() {
        super.init()
    }

    open var name: String?

    open var type: LightType {
        get { _state.current.type }
        set { _change { $0.type = newValue } }
    }

    /// The colour of the light: an NSColor or a CGColor. The default is white.
    open var color: Any {
        get { _state.current.color }
        set { _change { $0.color = newValue } }
    }

    /// The colour temperature in kelvin, which tints `color`. 6500 is neutral.
    open var temperature: CGFloat {
        get { _state.current.temperature }
        set { _change { $0.temperature = newValue } }
    }

    /// The brightness in lumens. 1000 is the brightness of a neutral scene.
    open var intensity: CGFloat {
        get { _state.current.intensity }
        set { _change { $0.intensity = newValue } }
    }

    open var castsShadow: Bool {
        get { _state.current.castsShadow }
        set { _change { $0.castsShadow = newValue } }
    }

    /// The nodes the light shines on: those whose category shares a bit with it.
    open var categoryBitMask: Int {
        get { _state.current.categoryBitMask }
        set { _change { $0.categoryBitMask = newValue } }
    }

    /// The distance at which a point light starts to fade.
    open var attenuationStartDistance: CGFloat {
        get { _state.current.attenuationStartDistance }
        set { _change { $0.attenuationStartDistance = newValue } }
    }
    /// The distance at which a point light has faded out; 0 for no fading.
    open var attenuationEndDistance: CGFloat {
        get { _state.current.attenuationEndDistance }
        set { _change { $0.attenuationEndDistance = newValue } }
    }
    open var attenuationFalloffExponent: CGFloat {
        get { _state.current.attenuationFalloffExponent }
        set { _change { $0.attenuationFalloffExponent = newValue } }
    }

    /// The angle in degrees within which a spot light is at full strength.
    open var spotInnerAngle: CGFloat {
        get { _state.current.spotInnerAngle }
        set { _change { $0.spotInnerAngle = newValue } }
    }
    /// The angle in degrees at which a spot light fades out.
    open var spotOuterAngle: CGFloat {
        get { _state.current.spotOuterAngle }
        set { _change { $0.spotOuterAngle = newValue } }
    }

    /// A light with the same settings. A subclass must override this to
    /// create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard Swift.type(of: self) == SCNLight.self else {
            unimplemented("SCNLight.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNLight()
        copy.name = name
        let values = _state.current
        copy._change { $0 = values }
        return copy
    }
}
