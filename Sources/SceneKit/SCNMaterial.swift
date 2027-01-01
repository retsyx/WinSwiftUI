// Materials: how a surface responds to light.

import ShimSupport

// MARK: Shader modifiers

/// A point in SceneKit's shader where a shader modifier's source is inserted.
public struct SCNShaderModifierEntryPoint: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(rawValue: String) { self.rawValue = rawValue }

    /// Changes the vertex before it is transformed.
    public static let geometry = SCNShaderModifierEntryPoint("SCNShaderModifierEntryPointGeometry")
    /// Changes the surface properties before lighting.
    public static let surface = SCNShaderModifierEntryPoint("SCNShaderModifierEntryPointSurface")
    /// Replaces the contribution of each light.
    public static let lightingModel = SCNShaderModifierEntryPoint("SCNShaderModifierEntryPointLightingModel")
    /// Changes the colour of the fragment after lighting.
    public static let fragment = SCNShaderModifierEntryPoint("SCNShaderModifierEntryPointFragment")
}

/// An object whose rendering can be customised with shader source.
///
/// `shaderModifiers` is an optional requirement in Apple's protocol. Here it
/// is an ordinary requirement with a default implementation that has no
/// modifiers and traps when one is assigned, as a call to an unimplemented
/// optional method would.
public protocol SCNShadable: NSObjectProtocol {
    /// Shader source snippets, by the point at which each is inserted.
    var shaderModifiers: [SCNShaderModifierEntryPoint: String]? { get set }
}

extension SCNShadable {
    public var shaderModifiers: [SCNShaderModifierEntryPoint: String]? {
        get { nil }
        set { unimplemented() }
    }
}

// MARK: Material properties

/// How a texture is sampled between its texels and between its mipmap levels.
public enum SCNFilterMode: Int, Sendable {
    case none = 0
    case nearest = 1
    case linear = 2
}

/// What a texture shows outside the 0...1 range of texture coordinates.
public enum SCNWrapMode: Int, Sendable {
    case clamp = 1
    case `repeat` = 2
    case clampToBorder = 3
    case mirror = 4
}

/// One visual property of a material, a scene background or a light: a
/// colour, a number or an image, and how an image is mapped.
open class SCNMaterialProperty: NSObject, SceneObject {
    struct Values {
        var contents: Any?
        var intensity: CGFloat = 1
        var minificationFilter: SCNFilterMode = .linear
        var magnificationFilter: SCNFilterMode = .linear
        var mipFilter: SCNFilterMode = .nearest
        var contentsTransform: SCNMatrix4 = SCNMatrix4Identity
        var wrapS: SCNWrapMode = .clamp
        var wrapT: SCNWrapMode = .clamp
        var mappingChannel: Int = 0
        var maxAnisotropy: CGFloat = 1
    }

    final var _state = SceneValues(Values())

    public override init() {
        super.init()
    }

    /// A property with contents.
    public convenience init(contents: Any) {
        self.init()
        self.contents = contents
    }

    /// The colour (an NSColor or a CGColor), number (an NSNumber, for scalar
    /// properties such as metalness) or image the property takes its value
    /// from. Nil stands for the default of the slot the property fills: for
    /// example white for a material's `diffuse` and black for its `emission`.
    open var contents: Any? {
        get { _state.current.contents }
        set { _change { $0.contents = newValue } }
    }

    /// A factor applied to the contents.
    open var intensity: CGFloat {
        get { _state.current.intensity }
        set { _change { $0.intensity = newValue } }
    }

    open var minificationFilter: SCNFilterMode {
        get { _state.current.minificationFilter }
        set { _change { $0.minificationFilter = newValue } }
    }
    open var magnificationFilter: SCNFilterMode {
        get { _state.current.magnificationFilter }
        set { _change { $0.magnificationFilter = newValue } }
    }
    open var mipFilter: SCNFilterMode {
        get { _state.current.mipFilter }
        set { _change { $0.mipFilter = newValue } }
    }
    open var contentsTransform: SCNMatrix4 {
        get { _state.current.contentsTransform }
        set { _change { $0.contentsTransform = newValue } }
    }
    open var wrapS: SCNWrapMode {
        get { _state.current.wrapS }
        set { _change { $0.wrapS = newValue } }
    }
    open var wrapT: SCNWrapMode {
        get { _state.current.wrapT }
        set { _change { $0.wrapT = newValue } }
    }
    /// Which set of texture coordinates maps an image.
    open var mappingChannel: Int {
        get { _state.current.mappingChannel }
        set { _change { $0.mappingChannel = newValue } }
    }
    open var maxAnisotropy: CGFloat {
        get { _state.current.maxAnisotropy }
        set { _change { $0.maxAnisotropy = newValue } }
    }

    /// Copies every setting of this property into another.
    func copySettings(to other: SCNMaterialProperty) {
        let values = _state.current
        other._change { $0 = values }
    }
}

// MARK: Material settings

/// Whether polygons are filled or drawn as outlines.
public enum SCNFillMode: UInt, Sendable {
    case fill = 0
    case lines = 1
}

/// Which side of a surface is not drawn.
public enum SCNCullMode: Int, Sendable {
    case back = 0
    case front = 1
}

/// How a material's transparency is computed.
public enum SCNTransparencyMode: Int, Sendable {
    /// Opacity comes from the alpha channel of the colours.
    case aOne = 0
    /// Opacity comes from the luminance of the colours.
    case rgbZero = 1
    /// Like `aOne`, and only the surface nearest the viewer is drawn.
    case singleLayer = 2
    /// Like `aOne`, with back faces drawn before front faces.
    case dualLayer = 3

    public static var `default`: SCNTransparencyMode { .aOne }
}

/// How a material's colour combines with what is already drawn.
public enum SCNBlendMode: Int, Sendable {
    case alpha = 0
    case add = 1
    case subtract = 2
    case multiply = 3
    case screen = 4
    case replace = 5
    case max = 6
}

/// The colour channels a material may write.
public struct SCNColorMask: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let red = SCNColorMask(rawValue: 0x1 << 3)
    public static let green = SCNColorMask(rawValue: 0x1 << 2)
    public static let blue = SCNColorMask(rawValue: 0x1 << 1)
    public static let alpha = SCNColorMask(rawValue: 0x1 << 0)
    public static let all: SCNColorMask = [.red, .green, .blue, .alpha]
}

/// The appearance of a geometry's surface.
open class SCNMaterial: NSObject, NSCopying, SCNShadable, SceneObject {
    /// The formula that combines a material's properties with the lights.
    public struct LightingModel: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(_ rawValue: String) { self.rawValue = rawValue }
        public init(rawValue: String) { self.rawValue = rawValue }

        public static let phong = LightingModel("SCNLightingModelPhong")
        public static let blinn = LightingModel("SCNLightingModelBlinn")
        public static let lambert = LightingModel("SCNLightingModelLambert")
        /// The surface shows its colour unaffected by lights.
        public static let constant = LightingModel("SCNLightingModelConstant")
        public static let physicallyBased = LightingModel("SCNLightingModelPhysicallyBased")
        public static let shadowOnly = LightingModel("SCNLightingModelShadowOnly")
    }

    struct Values {
        var name: String?
        var shininess: CGFloat = 1
        var transparency: CGFloat = 1
        var lightingModel: LightingModel = .blinn
        var isLitPerPixel: Bool = true
        var isDoubleSided: Bool = false
        var fillMode: SCNFillMode = .fill
        var cullMode: SCNCullMode = .back
        var transparencyMode: SCNTransparencyMode = .default
        var locksAmbientWithDiffuse: Bool = true
        var writesToDepthBuffer: Bool = true
        var colorBufferWriteMask: SCNColorMask = .all
        var readsFromDepthBuffer: Bool = true
        var fresnelExponent: CGFloat = 3
        var blendMode: SCNBlendMode = .alpha
        var shaderModifiers: [SCNShaderModifierEntryPoint: String]?
        /// What `setValue(_:forKey:)` has set, which the renderer reads for the
        /// modifiers' arguments.
        var customValues: [String: Any] = [:]
    }

    final var _state = SceneValues(Values())

    public override init() {
        super.init()
    }

    open var name: String? {
        get { _state.current.name }
        set { _change { $0.name = newValue } }
    }

    // MARK: Visual properties

    /// The base colour.
    open private(set) var diffuse = SCNMaterialProperty()
    /// The response to ambient light.
    open private(set) var ambient = SCNMaterialProperty()
    /// The colour of highlights, for the Phong and Blinn models.
    open private(set) var specular = SCNMaterialProperty()
    /// Light the surface gives off by itself.
    open private(set) var emission = SCNMaterialProperty()
    /// The opacity of each point of the surface.
    open private(set) var transparent = SCNMaterialProperty()
    /// What the surface reflects.
    open private(set) var reflective = SCNMaterialProperty()
    /// A colour multiplied into the result of lighting.
    open private(set) var multiply = SCNMaterialProperty()
    /// A map of surface normals.
    open private(set) var normal = SCNMaterialProperty()
    open private(set) var displacement = SCNMaterialProperty()
    open private(set) var ambientOcclusion = SCNMaterialProperty()
    open private(set) var selfIllumination = SCNMaterialProperty()
    /// How metallic the surface is, for the physically based model: 0 to 1.
    open private(set) var metalness = SCNMaterialProperty()
    /// How rough the surface is, for the physically based model: 0 to 1.
    open private(set) var roughness = SCNMaterialProperty()

    /// The sharpness of specular highlights.
    open var shininess: CGFloat {
        get { _state.current.shininess }
        set { _change { $0.shininess = newValue } }
    }

    /// The opacity of the whole surface, from 0 to 1.
    open var transparency: CGFloat {
        get { _state.current.transparency }
        set { _change { $0.transparency = newValue } }
    }

    open var lightingModel: LightingModel {
        get { _state.current.lightingModel }
        set { _change { $0.lightingModel = newValue } }
    }

    open var isLitPerPixel: Bool {
        get { _state.current.isLitPerPixel }
        set { _change { $0.isLitPerPixel = newValue } }
    }

    /// Whether both sides of the surface are drawn.
    open var isDoubleSided: Bool {
        get { _state.current.isDoubleSided }
        set { _change { $0.isDoubleSided = newValue } }
    }

    open var fillMode: SCNFillMode {
        get { _state.current.fillMode }
        set { _change { $0.fillMode = newValue } }
    }
    open var cullMode: SCNCullMode {
        get { _state.current.cullMode }
        set { _change { $0.cullMode = newValue } }
    }
    open var transparencyMode: SCNTransparencyMode {
        get { _state.current.transparencyMode }
        set { _change { $0.transparencyMode = newValue } }
    }

    /// Whether the ambient property follows the diffuse property.
    open var locksAmbientWithDiffuse: Bool {
        get { _state.current.locksAmbientWithDiffuse }
        set { _change { $0.locksAmbientWithDiffuse = newValue } }
    }

    /// Whether drawing the surface records its depth.
    open var writesToDepthBuffer: Bool {
        get { _state.current.writesToDepthBuffer }
        set { _change { $0.writesToDepthBuffer = newValue } }
    }

    /// The colour channels drawing the surface may change.
    open var colorBufferWriteMask: SCNColorMask {
        get { _state.current.colorBufferWriteMask }
        set { _change { $0.colorBufferWriteMask = newValue } }
    }

    /// Whether the surface is hidden behind nearer surfaces already drawn.
    open var readsFromDepthBuffer: Bool {
        get { _state.current.readsFromDepthBuffer }
        set { _change { $0.readsFromDepthBuffer = newValue } }
    }

    open var fresnelExponent: CGFloat {
        get { _state.current.fresnelExponent }
        set { _change { $0.fresnelExponent = newValue } }
    }

    open var blendMode: SCNBlendMode {
        get { _state.current.blendMode }
        set { _change { $0.blendMode = newValue } }
    }

    // MARK: Shader modifiers and their arguments

    open var shaderModifiers: [SCNShaderModifierEntryPoint: String]? {
        get { _state.current.shaderModifiers }
        set { _change { $0.shaderModifiers = newValue } }
    }

    /// Sets the value of a custom shader argument, such as one a shader
    /// modifier declares. This stands in for key-value coding, which SceneKit
    /// uses for these values and which has no general form here.
    open func setValue(_ value: Any?, forKey key: String) {
        _change { $0.customValues[key] = value }
    }

    /// The value last set for a custom shader argument.
    open func value(forKey key: String) -> Any? {
        _state.current.customValues[key]
    }

    // MARK: Copying

    /// A material with the same settings, drawn the same way: the values set
    /// with `setValue(_:forKey:)` for its shader modifiers' arguments are
    /// carried over with the modifiers that read them, and the copy's are
    /// its own from then on. (A copy without them would draw its modifiers
    /// with every argument zero; LAD's captures, which draw copied materials
    /// and pass on macOS, rely on the values coming with the copy.) A
    /// subclass must override this to create its own type.
    open func copy(with zone: NSZone? = nil) -> Any {
        guard type(of: self) == SCNMaterial.self else {
            unimplemented("SCNMaterial.copy(with:) of a subclass; override it to create the subclass")
        }
        let copy = SCNMaterial()
        let values = _state.current
        copy._change { $0 = values }
        diffuse.copySettings(to: copy.diffuse)
        ambient.copySettings(to: copy.ambient)
        specular.copySettings(to: copy.specular)
        emission.copySettings(to: copy.emission)
        transparent.copySettings(to: copy.transparent)
        reflective.copySettings(to: copy.reflective)
        multiply.copySettings(to: copy.multiply)
        normal.copySettings(to: copy.normal)
        displacement.copySettings(to: copy.displacement)
        ambientOcclusion.copySettings(to: copy.ambientOcclusion)
        selfIllumination.copySettings(to: copy.selfIllumination)
        metalness.copySettings(to: copy.metalness)
        roughness.copySettings(to: copy.roughness)
        return copy
    }
}
