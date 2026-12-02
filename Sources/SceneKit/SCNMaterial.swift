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
open class SCNMaterialProperty: NSObject {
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
    open var contents: Any?

    /// A factor applied to the contents.
    open var intensity: CGFloat = 1

    open var minificationFilter: SCNFilterMode = .linear
    open var magnificationFilter: SCNFilterMode = .linear
    open var mipFilter: SCNFilterMode = .nearest
    open var contentsTransform: SCNMatrix4 = SCNMatrix4Identity
    open var wrapS: SCNWrapMode = .clamp
    open var wrapT: SCNWrapMode = .clamp
    /// Which set of texture coordinates maps an image.
    open var mappingChannel: Int = 0
    open var maxAnisotropy: CGFloat = 1

    /// Copies every setting of this property into another.
    func copySettings(to other: SCNMaterialProperty) {
        other.contents = contents
        other.intensity = intensity
        other.minificationFilter = minificationFilter
        other.magnificationFilter = magnificationFilter
        other.mipFilter = mipFilter
        other.contentsTransform = contentsTransform
        other.wrapS = wrapS
        other.wrapT = wrapT
        other.mappingChannel = mappingChannel
        other.maxAnisotropy = maxAnisotropy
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
open class SCNMaterial: NSObject, NSCopying, SCNShadable {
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

    public override init() {
        super.init()
    }

    open var name: String?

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
    open var shininess: CGFloat = 1

    /// The opacity of the whole surface, from 0 to 1.
    open var transparency: CGFloat = 1

    open var lightingModel: LightingModel = .blinn

    open var isLitPerPixel: Bool = true

    /// Whether both sides of the surface are drawn.
    open var isDoubleSided: Bool = false

    open var fillMode: SCNFillMode = .fill
    open var cullMode: SCNCullMode = .back
    open var transparencyMode: SCNTransparencyMode = .default

    /// Whether the ambient property follows the diffuse property.
    open var locksAmbientWithDiffuse: Bool = true

    /// Whether drawing the surface records its depth.
    open var writesToDepthBuffer: Bool = true

    /// The colour channels drawing the surface may change.
    open var colorBufferWriteMask: SCNColorMask = .all

    /// Whether the surface is hidden behind nearer surfaces already drawn.
    open var readsFromDepthBuffer: Bool = true

    open var fresnelExponent: CGFloat = 3

    open var blendMode: SCNBlendMode = .alpha

    // MARK: Shader modifiers and their arguments

    open var shaderModifiers: [SCNShaderModifierEntryPoint: String]?

    private var customValues: [String: Any] = [:]

    /// Sets the value of a custom shader argument, such as one a shader
    /// modifier declares. This stands in for key-value coding, which SceneKit
    /// uses for these values and which has no general form here.
    open func setValue(_ value: Any?, forKey key: String) {
        customValues[key] = value
    }

    /// The value last set for a custom shader argument.
    open func value(forKey key: String) -> Any? {
        customValues[key]
    }

    /// Every value set with `setValue(_:forKey:)`, which the renderer reads
    /// for the modifiers' arguments.
    var _customValues: [String: Any] { customValues }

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
        copy.name = name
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
        copy.shininess = shininess
        copy.transparency = transparency
        copy.lightingModel = lightingModel
        copy.isLitPerPixel = isLitPerPixel
        copy.isDoubleSided = isDoubleSided
        copy.fillMode = fillMode
        copy.cullMode = cullMode
        copy.transparencyMode = transparencyMode
        copy.locksAmbientWithDiffuse = locksAmbientWithDiffuse
        copy.writesToDepthBuffer = writesToDepthBuffer
        copy.colorBufferWriteMask = colorBufferWriteMask
        copy.readsFromDepthBuffer = readsFromDepthBuffer
        copy.fresnelExponent = fresnelExponent
        copy.blendMode = blendMode
        copy.shaderModifiers = shaderModifiers
        copy.customValues = customValues
        return copy
    }
}
