// A material as one frame draws it: its colours and numbers resolved to the
// linear values the surface shader reads, and the fixed-function state it
// asks for. Taken while the scene is locked, so that the frame does not
// depend on the material changing while it is encoded.

import ShimSupport
import WSUShaderTranslator

// MARK: Colours and numbers

enum RenderValues {
    /// The sRGB transfer function undone, keeping the sign for extended values.
    static func linear(_ encoded: Double) -> Float {
        let magnitude = abs(encoded)
        let value = magnitude <= 0.04045 ? magnitude / 12.92 : pow((magnitude + 0.055) / 1.055, 2.4)
        return Float(encoded < 0 ? -value : value)
    }

    /// A colour as linear sRGB with straight alpha, or nil when `value` is
    /// not a colour.
    static func linearColor(_ value: Any) -> SIMD4<Float>? {
        let color: NSColor
        if let value = value as? NSColor {
            color = value
        } else if let value = value as? CGColor {
            guard let converted = NSColor(cgColor: value) else {
                unimplemented(case: "a CGColor in the colour space \(value.colorSpace?.name.map { String(describing: $0) } ?? "nil"), for rendering")
            }
            color = converted
        } else {
            return nil
        }
        guard let rgb = color.usingColorSpace(.extendedSRGB) else {
            unimplemented(case: "an NSColor that has no sRGB value (a pattern), for rendering")
        }
        return SIMD4(linear(Double(rgb.redComponent)), linear(Double(rgb.greenComponent)), linear(Double(rgb.blueComponent)),
                     Float(rgb.alphaComponent))
    }

    /// A number, or nil when `value` is not one.
    static func number(_ value: Any) -> Double? {
        switch value {
        case let value as NSNumber: return value.doubleValue
        case let value as Double: return value
        case let value as Float: return Double(value)
        case let value as CGFloat: return Double(value)
        case let value as Int: return Double(value)
        case let value as Int32: return Double(value)
        case let value as UInt32: return Double(value)
        case let value as Bool: return value ? 1 : 0
        default: return nil
        }
    }

    /// The value of a colour property: linear, straight alpha, colour
    /// components multiplied by the property's intensity.
    static func color(of property: SCNMaterialProperty.Values, default fallback: SIMD4<Float>, _ name: String) -> SIMD4<Float> {
        let intensity = Float(property.intensity)
        var value: SIMD4<Float>
        if let contents = property.contents {
            if let color = linearColor(contents) {
                value = color
            } else if let number = number(contents) {
                value = SIMD4(Float(number), Float(number), Float(number), 1)
            } else {
                unimplemented(case: "SCNMaterial.\(name) with contents of type \(type(of: contents)), for rendering (textures are not drawn)")
            }
        } else {
            value = fallback
        }
        return SIMD4(value.x * intensity, value.y * intensity, value.z * intensity, value.w)
    }

    /// The value of a scalar property (metalness, roughness): a number, or a
    /// colour's luminance; times the property's intensity.
    static func scalar(of property: SCNMaterialProperty.Values, default fallback: Float, _ name: String) -> Float {
        guard let contents = property.contents else { return fallback * Float(property.intensity) }
        if let number = number(contents) { return Float(number) * Float(property.intensity) }
        if let color = linearColor(contents) {
            return (0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z) * Float(property.intensity)
        }
        unimplemented(case: "SCNMaterial.\(name) with contents of type \(type(of: contents)), for rendering (textures are not drawn)")
    }
}

// MARK: Materials

/// What a material asks of the pipeline and the encoder, besides its values.
struct MaterialRenderState: Hashable {
    var lighting: SurfaceLighting
    var blendMode: SCNBlendMode
    var writeMask: SCNColorMask.RawValue
    var readsDepth: Bool
    var writesDepth: Bool
    var cullMode: MTLCullMode
    var fillMode: MTLTriangleFillMode
    var singleLayer: Bool
}

/// A material as one frame draws it.
struct MaterialSnapshot {
    var state: MaterialRenderState
    var diffuse: SIMD4<Float>
    var ambient: SIMD4<Float>
    var specular: SIMD4<Float>
    var emission: SIMD4<Float>
    var selfIllumination: SIMD4<Float>
    var multiply: SIMD4<Float>
    var transparent: SIMD4<Float>
    var reflective: SIMD4<Float>
    var metalness: Float
    var roughness: Float
    var shininess: Float
    var fresnelExponent: Float
    var transparency: Float
    var locksAmbientWithDiffuse: Bool
    /// The modifiers, by the raw value of their entry points.
    var modifiers: [String: String]
    /// Values set with `setValue(_:forKey:)`, for the modifiers' arguments.
    var values: [String: Any]
    var name: String?

    /// Whether the material's own values make it transparent: the opacity
    /// of its diffuse colour, transparent colour or transparency is below 1.
    var hasTransparentValues: Bool { diffuse.w < 1 || transparent.w < 1 || transparency < 1 }

    /// The material as renderers show it, or as the app has set it, for
    /// preparing what no frame shows yet. The caller holds SCNTransaction's lock.
    init(_ object: SCNMaterial, asShown: Bool) {
        let material = object._state[asShown: asShown]
        func values(_ property: SCNMaterialProperty) -> SCNMaterialProperty.Values { property._state[asShown: asShown] }
        let lighting = SurfaceLighting(material.lightingModel)
        switch material.transparencyMode {
        case .aOne, .singleLayer: break
        case .rgbZero: unimplemented(case: "SCNMaterial.transparencyMode .rgbZero, for rendering")
        case .dualLayer: unimplemented(case: "SCNMaterial.transparencyMode .dualLayer, for rendering")
        }
        let cull: MTLCullMode = material.isDoubleSided ? .none : (material.cullMode == .back ? .back : .front)
        state = MaterialRenderState(lighting: lighting, blendMode: material.blendMode,
                                    writeMask: material.colorBufferWriteMask.rawValue,
                                    readsDepth: material.readsFromDepthBuffer, writesDepth: material.writesToDepthBuffer,
                                    cullMode: cull, fillMode: material.fillMode == .lines ? .lines : .fill,
                                    singleLayer: material.transparencyMode == .singleLayer)
        // Properties the surface shader has no use for yet: drawing them
        // would need textures or the environment.
        for (property, name) in [(object.normal, "normal"), (object.displacement, "displacement"),
                                 (object.ambientOcclusion, "ambientOcclusion"),
                                 (object.selfIllumination, "selfIllumination"), (object.reflective, "reflective")]
        where values(property).contents != nil {
            unimplemented(case: "SCNMaterial.\(name) with contents, for rendering")
        }
        diffuse = RenderValues.color(of: values(object.diffuse), default: SIMD4(1, 1, 1, 1), "diffuse")
        ambient = RenderValues.color(of: values(object.ambient), default: SIMD4(0, 0, 0, 1), "ambient")
        specular = RenderValues.color(of: values(object.specular), default: SIMD4(0, 0, 0, 1), "specular")
        emission = RenderValues.color(of: values(object.emission), default: SIMD4(0, 0, 0, 1), "emission")
        selfIllumination = SIMD4(0, 0, 0, 1)
        multiply = RenderValues.color(of: values(object.multiply), default: SIMD4(1, 1, 1, 1), "multiply")
        transparent = RenderValues.color(of: values(object.transparent), default: SIMD4(1, 1, 1, 1), "transparent")
        reflective = SIMD4(0, 0, 0, 1)
        metalness = RenderValues.scalar(of: values(object.metalness), default: 0, "metalness")
        roughness = RenderValues.scalar(of: values(object.roughness), default: 0.5, "roughness")
        shininess = Float(material.shininess)
        fresnelExponent = Float(material.fresnelExponent)
        transparency = Float(material.transparency)
        locksAmbientWithDiffuse = material.locksAmbientWithDiffuse
        modifiers = material.shaderModifiers.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.key.rawValue, $0.value) }) } ?? [:]
        self.values = material.customValues
        name = material.name
    }

    /// The material's values as the surface shader's `SCNMaterialBuffer`.
    func write(to writer: ShaderValueWriter, opacity: Float) {
        let layout = SurfaceShader.materialLayout
        writer.float4(diffuse, at: layout.offset(of: "diffuse"))
        writer.float4(ambient, at: layout.offset(of: "ambient"))
        writer.float4(specular, at: layout.offset(of: "specular"))
        writer.float4(emission, at: layout.offset(of: "emission"))
        writer.float4(selfIllumination, at: layout.offset(of: "selfIllumination"))
        writer.float4(multiply, at: layout.offset(of: "multiply"))
        writer.float4(transparent, at: layout.offset(of: "transparent"))
        writer.float4(reflective, at: layout.offset(of: "reflective"))
        writer.float(metalness, at: layout.offset(of: "metalness"))
        writer.float(roughness, at: layout.offset(of: "roughness"))
        writer.float(shininess, at: layout.offset(of: "shininess"))
        writer.float(fresnelExponent, at: layout.offset(of: "fresnelExponent"))
        writer.float(transparency * opacity, at: layout.offset(of: "transparency"))
        writer.float(locksAmbientWithDiffuse ? 1 : 0, at: layout.offset(of: "locksAmbientWithDiffuse"))
    }
}

// MARK: Fixed-function state

extension SCNBlendMode {
    /// How the mode blends into a colour attachment. The surface shader's
    /// colour is premultiplied by its opacity, so `alpha` is source-over with
    /// premultiplied colour, and `add` adds the premultiplied colour.
    func configure(_ attachment: MTLRenderPipelineColorAttachmentDescriptor) {
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        switch self {
        case .alpha:
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .add:
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
        case .subtract:
            // What is drawn less this colour.
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
            attachment.rgbBlendOperation = .reverseSubtract
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
            attachment.alphaBlendOperation = .reverseSubtract
        case .multiply:
            attachment.sourceRGBBlendFactor = .destinationColor
            attachment.destinationRGBBlendFactor = .zero
            attachment.sourceAlphaBlendFactor = .destinationAlpha
            attachment.destinationAlphaBlendFactor = .zero
        case .screen:
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceColor
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case .replace:
            attachment.isBlendingEnabled = false
        case .max:
            attachment.sourceRGBBlendFactor = .one
            attachment.destinationRGBBlendFactor = .one
            attachment.rgbBlendOperation = .max
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
            attachment.alphaBlendOperation = .max
        }
    }
}

extension MTLColorWriteMask {
    init(_ mask: SCNColorMask) {
        var result: MTLColorWriteMask = []
        if mask.contains(.red) { result.insert(.red) }
        if mask.contains(.green) { result.insert(.green) }
        if mask.contains(.blue) { result.insert(.blue) }
        if mask.contains(.alpha) { result.insert(.alpha) }
        self = result
    }
}
