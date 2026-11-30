// The surface shader: SceneKit's shader for one material on one geometry,
// written in Metal Shading Language with SceneKit's own names, and the
// splicing of shader modifiers into it.
//
// The shader grows from the stand-in the shader translator spike proved
// (`SceneKitShaderHost` in WSUShaderTranslator). Its structures carry the
// names and members Apple documents for shader modifiers (`scn_frame`,
// `scn_node`, `_geometry`, `_surface`, `_output`), so that an app's
// modifiers compile against it unchanged. A program is generated for a
// variant: the lighting model, which vertex inputs the geometry has, and the
// modifiers' text. The text goes through the Metal shim's
// `makeLibrary(source:)` like any app's shader.
//
// Buffers, by Metal index:
//   0  scn_frame     SCNSceneBuffer, per frame, both stages
//   1  scn_node      SCNNodeBuffer, per draw, both stages
//   2  scn_arguments the modifiers' `#pragma arguments`, per draw
//   3  scn_material  the material's values, per draw, fragment stage
//   4… the geometry's sources, one vertex buffer each
//
// Lighting is plausible, not SceneKit's to the bit (see `lightingCode`).
// Colours are linear; the pass's sRGB format encodes them. The fragment's
// colour is premultiplied by its opacity, which the blend modes expect.

import ShimSupport
import WSUShaderTranslator

/// The lighting formulas the surface shader has.
enum SurfaceLighting: String, Hashable {
    case constant, physicallyBased, blinn, phong, lambert

    init(_ model: SCNMaterial.LightingModel) {
        switch model {
        case .constant: self = .constant
        case .physicallyBased: self = .physicallyBased
        case .blinn: self = .blinn
        case .phong: self = .phong
        case .lambert: self = .lambert
        default: unimplemented(case: "SCNMaterial.lightingModel \(model.rawValue), for rendering")
        }
    }
}

/// Which vertex inputs a geometry gives the shader, besides positions.
struct SurfaceInputs: Hashable {
    var normal = false
    var tangent = false
    var color = false
    /// Texture coordinate channels 0 to count - 1.
    var texcoordCount = 0
}

/// Everything the text of a program depends on.
struct SurfaceProgramKey: Hashable {
    var lighting: SurfaceLighting
    var inputs: SurfaceInputs
    /// The geometry's modifiers and the material's, by the raw value of
    /// their entry points.
    var geometryModifiers: [String: String]
    var materialModifiers: [String: String]
}

/// The generated Metal source of one program and what the renderer needs to
/// feed it.
struct SurfaceProgramSource {
    let source: String
    /// The snippet each line of `source` came from (index 0 is line 1), or
    /// nil for a line of the surface shader itself.
    let origins: [(piece: String, line: Int)?]
    /// The modifiers' arguments as one struct, or nil when they have none.
    let arguments: ShaderStructLayout?
    /// For each argument: whether a geometry's modifier declares it (so its
    /// value is looked up on the geometry first).
    let argumentsFromGeometry: Set<String>
    let vertexReadsArguments: Bool
    let fragmentReadsArguments: Bool
    /// `#pragma opaque` or `#pragma transparent` of the modifiers.
    let transparency: ShaderModifier.Transparency?
}

enum SurfaceShader {
    static let vertexFunction = "scn_vertex"
    static let fragmentFunction = "scn_fragment"

    static let frameBufferIndex = 0
    static let nodeBufferIndex = 1
    static let argumentsBufferIndex = 2
    static let materialBufferIndex = 3
    static let firstVertexBufferIndex = 4

    /// Lights other than ambient ones that one frame can have.
    static let maximumLights = 8
    /// Texture coordinate channels a geometry can give the shader.
    static let maximumTexcoords = 8

    /// Vertex attribute slots; texture coordinate channel k is `texcoord + k`.
    enum Slot {
        static let position = 0
        static let normal = 1
        static let tangent = 2
        static let color = 3
        static let texcoord = 4
    }

    // MARK: The structures

    /// `scn_frame`. The members up to `environmentIntensity` are those
    /// Apple documents for shader modifiers; `scn_`-prefixed ones are the
    /// renderer's own: the lights, which SceneKit's shader keeps elsewhere.
    static let frameLayout = ShaderStructLayout(name: "SCNSceneBuffer", members: [
        ("float4x4", "viewTransform", 1),
        ("float4x4", "inverseViewTransform", 1),
        ("float4x4", "projectionTransform", 1),
        ("float4x4", "viewProjectionTransform", 1),
        ("float4x4", "viewToCubeTransform", 1),
        ("float4x4", "lastFrameViewProjectionTransform", 1),
        ("float4x4", "inverseProjectionTransform", 1),
        ("float4x4", "inverseViewProjectionTransform", 1),
        ("float4x4", "inverseTransposeViewTransform", 1),
        ("float4", "ambientLightingColor", 1),
        ("float4", "fogColor", 1),
        ("float3", "fogParameters", 1),
        ("float2", "inverseResolution", 1),
        ("float2", "nearFar", 1),
        ("float4", "viewportSize", 1),
        ("float", "time", 1),
        ("float", "sinTime", 1),
        ("float", "cosTime", 1),
        ("float", "random01", 1),
        ("float", "motionBlurIntensity", 1),
        ("float", "environmentIntensity", 1),
        // Colour × intensity / 1000, linear.
        ("float4", "scn_lightColor", maximumLights),
        // Directional: the direction toward the light, view space, w = 0.
        // Omni: the light's position, view space, w = 1.
        ("float4", "scn_lightVector", maximumLights),
        // x start, y end, z falloff exponent, w 1 when the light fades.
        ("float4", "scn_lightAttenuation", maximumLights),
        ("int", "scn_lightCount", 1),
        ("float", "scn_isPerspective", 1),
    ])

    /// `scn_node`, as Apple documents it, and the lights that reach the node.
    static let nodeLayout = ShaderStructLayout(name: "SCNNodeBuffer", members: [
        ("float4x4", "modelTransform", 1),
        ("float4x4", "inverseModelTransform", 1),
        ("float4x4", "modelViewTransform", 1),
        ("float4x4", "inverseModelViewTransform", 1),
        ("float4x4", "normalTransform", 1),
        ("float4x4", "modelViewProjectionTransform", 1),
        ("float4x4", "inverseModelViewProjectionTransform", 1),
        ("float2x3", "boundingBox", 1),
        ("float2x3", "worldBoundingBox", 1),
        // The ambient lights that reach this node, together.
        ("float4", "scn_ambient", 1),
        // Bit i set: light i of the frame reaches this node.
        ("uint", "scn_lightMask", 1),
    ])

    /// The material's values, linear colours already multiplied by their
    /// property's intensity. Not a SceneKit structure.
    static let materialLayout = ShaderStructLayout(name: "SCNMaterialBuffer", members: [
        ("float4", "diffuse", 1),
        ("float4", "ambient", 1),
        ("float4", "specular", 1),
        ("float4", "emission", 1),
        ("float4", "selfIllumination", 1),
        ("float4", "multiply", 1),
        ("float4", "transparent", 1),
        ("float4", "reflective", 1),
        ("float", "metalness", 1),
        ("float", "roughness", 1),
        ("float", "shininess", 1),
        ("float", "fresnelExponent", 1),
        // The material's transparency times the node's opacity.
        ("float", "transparency", 1),
        ("float", "locksAmbientWithDiffuse", 1),
    ])

    /// `_geometry`, `_surface` and `_output`, with the members Apple documents.
    private static let modifierStructs = """
    struct SCNShaderGeometry {
        float4 position;
        float3 normal;
        float4 tangent;
        float4 color;
        float2 texcoords[8];
    };

    struct SCNShaderSurface {
        float3 view;
        float3 position;
        float3 normal;
        float3 geometryNormal;
        float3 normalTS;
        float3 tangent;
        float3 bitangent;
        float4 ambient;
        float2 ambientTexcoord;
        float4 diffuse;
        float2 diffuseTexcoord;
        float4 specular;
        float2 specularTexcoord;
        float4 emission;
        float2 emissionTexcoord;
        float4 selfIllumination;
        float2 selfIlluminationTexcoord;
        float4 multiply;
        float2 multiplyTexcoord;
        float4 transparent;
        float2 transparentTexcoord;
        float4 reflective;
        float metalness;
        float2 metalnessTexcoord;
        float roughness;
        float2 roughnessTexcoord;
        float shininess;
        float fresnel;
        float ambientOcclusion;
    };

    struct SCNShaderOutput {
        float4 color;
    };
    """

    // MARK: Generating a program

    /// The pieces of one modifier, and where it came from.
    private struct Snippet {
        let entryPoint: ShaderModifierEntryPoint
        let modifier: ShaderModifier
        let piece: String
        let fromGeometry: Bool
    }

    /// The entry point a modifier key names.
    private static func entryPoint(_ rawValue: String) -> ShaderModifierEntryPoint {
        switch SCNShaderModifierEntryPoint(rawValue: rawValue) {
        case .geometry: return .geometry
        case .surface: return .surface
        case .fragment: return .fragment
        case .lightingModel: unimplemented(case: "the lightingModel shader modifier entry point")
        default: unimplemented(case: "the shader modifier entry point '\(rawValue)'")
        }
    }

    /// The program's Metal source. Throws `TranslationError` for a modifier
    /// that cannot be taken apart, naming the snippet and its line.
    static func source(for key: SurfaceProgramKey) throws -> SurfaceProgramSource {
        var snippets: [Snippet] = []
        for (owner, modifiers, fromGeometry) in [("geometry", key.geometryModifiers, true),
                                                 ("material", key.materialModifiers, false)] {
            for entry in ShaderModifierEntryPoint.allCases {
                guard let text = modifiers.first(where: { entryPoint($0.key) == entry })?.value else { continue }
                let piece = "\(entry.rawValue) shader modifier of the \(owner)"
                snippets.append(Snippet(entryPoint: entry, modifier: try ShaderModifier.parse(text, piece: piece),
                                        piece: piece, fromGeometry: fromGeometry))
            }
        }

        // The arguments of every modifier in one struct, and every varying.
        var arguments: [ShaderModifierDeclaration] = []
        var argumentPieces: [String: String] = [:]
        var fromGeometry = Set<String>()
        var varyings: [(declaration: ShaderModifierDeclaration, piece: String)] = []
        for snippet in snippets {
            for argument in snippet.modifier.arguments {
                if let existing = arguments.first(where: { $0.name == argument.name }) {
                    guard existing.type == argument.type else {
                        throw TranslationError("argument '\(argument.name)' is declared '\(argument.type)' here and '\(existing.type)' in the \(argumentPieces[argument.name]!)",
                                               at: SourceLocation(line: argument.line, column: 1), origin: snippet.piece)
                    }
                } else {
                    guard let type = ShaderValueType(name: argument.type), type.scalar != .bool else {
                        throw TranslationError("unsupported argument type '\(argument.type)'",
                                               at: SourceLocation(line: argument.line, column: 1), origin: snippet.piece)
                    }
                    _ = type
                    arguments.append(argument)
                    argumentPieces[argument.name] = snippet.piece
                }
                if snippet.fromGeometry { fromGeometry.insert(argument.name) }
            }
            for varying in snippet.modifier.varyings {
                if let existing = varyings.first(where: { $0.declaration.name == varying.name }) {
                    guard existing.declaration.type == varying.type else {
                        throw TranslationError("varying '\(varying.name)' is declared '\(varying.type)' here and '\(existing.declaration.type)' in the \(existing.piece)",
                                               at: SourceLocation(line: varying.line, column: 1), origin: snippet.piece)
                    }
                } else {
                    varyings.append((varying, snippet.piece))
                }
            }
        }
        let argumentsLayout = arguments.isEmpty ? nil : ShaderStructLayout(
            name: "scn_modifier_arguments", members: arguments.map { ($0.type, $0.name, 1) })
        let vertexReadsArguments = snippets.contains { $0.entryPoint == .geometry && !$0.modifier.arguments.isEmpty }
        let fragmentReadsArguments = snippets.contains { $0.entryPoint != .geometry && !$0.modifier.arguments.isEmpty }
        let transparency = snippets.compactMap(\.modifier.transparency).last

        var lines: [String] = []
        var origins: [(piece: String, line: Int)?] = []
        func host(_ text: String) {
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append(String(line))
                origins.append(nil)
            }
        }
        func snippetLine(_ text: String, _ piece: String, _ line: Int) {
            lines.append(text)
            origins.append((piece, line))
        }
        func bodies(_ entry: ShaderModifierEntryPoint) {
            for snippet in snippets where snippet.entryPoint == entry {
                host("    {")
                for argument in snippet.modifier.arguments {
                    snippetLine("        \(argument.type) \(argument.name) = scn_arguments.\(argument.name);", snippet.piece,
                                argument.line)
                }
                for line in snippet.modifier.body { snippetLine("        " + line.text, snippet.piece, line.line) }
                host("    }")
            }
        }

        let inputs = key.inputs
        host("#include <metal_stdlib>")
        host("using namespace metal;")
        host("")
        host(frameLayout.declaration)
        host("")
        host(nodeLayout.declaration)
        host("")
        host(materialLayout.declaration)
        host("")
        host(modifierStructs)
        host("")
        if let argumentsLayout {
            host("struct \(argumentsLayout.name) {")
            for argument in arguments {
                snippetLine("    \(argument.type) \(argument.name);", argumentPieces[argument.name]!, argument.line)
            }
            host("};")
            host("")
        }

        // The vertex inputs the geometry has.
        host("struct scn_vertex_input {")
        host("    float3 position [[attribute(\(Slot.position))]];")
        if inputs.normal { host("    float3 normal [[attribute(\(Slot.normal))]];") }
        if inputs.tangent { host("    float4 tangent [[attribute(\(Slot.tangent))]];") }
        if inputs.color { host("    float4 color [[attribute(\(Slot.color))]];") }
        for channel in 0..<inputs.texcoordCount { host("    float2 texcoord\(channel) [[attribute(\(Slot.texcoord + channel))]];") }
        host("};")
        host("")
        host("""
        struct scn_varyings {
            float4 fragmentPosition [[position]];
            float3 position;
            float3 normal;
            float4 tangent;
            float4 color;
            float2 texcoord0;
        """)
        for varying in varyings {
            snippetLine("    \(varying.declaration.type) \(varying.declaration.name);", varying.piece, varying.declaration.line)
        }
        host("};")
        host("")

        // The vertex function.
        host("""
        vertex scn_varyings scn_vertex(scn_vertex_input scn_in [[stage_in]],
                                       constant SCNSceneBuffer &scn_frame [[buffer(\(frameBufferIndex))]],
                                       constant SCNNodeBuffer &scn_node [[buffer(\(nodeBufferIndex))]]
        """)
        if vertexReadsArguments {
            host("                               , constant scn_modifier_arguments &scn_arguments [[buffer(\(argumentsBufferIndex))]]")
        }
        host("                               ) {")
        host("    scn_varyings out;")
        for varying in varyings {
            // HLSL wants every output written on every path.
            snippetLine("    out.\(varying.declaration.name) = \(varying.declaration.type)(0);", varying.piece,
                        varying.declaration.line)
        }
        host("    SCNShaderGeometry _geometry;")
        host("    _geometry.position = float4(scn_in.position, 1.0);")
        host("    _geometry.normal = \(inputs.normal ? "scn_in.normal" : "float3(0.0, 0.0, 0.0)");")
        host("    _geometry.tangent = \(inputs.tangent ? "scn_in.tangent" : "float4(0.0, 0.0, 0.0, 0.0)");")
        host("    _geometry.color = \(inputs.color ? "scn_in.color" : "float4(1.0, 1.0, 1.0, 1.0)");")
        for channel in 0..<maximumTexcoords {
            host("    _geometry.texcoords[\(channel)] = \(channel < inputs.texcoordCount ? "scn_in.texcoord\(channel)" : "float2(0.0, 0.0)");")
        }
        bodies(.geometry)
        host("""
            float4 scn_viewPosition = scn_node.modelViewTransform * _geometry.position;
            out.position = scn_viewPosition.xyz / scn_viewPosition.w;
            out.normal = (scn_node.normalTransform * float4(_geometry.normal, 0.0)).xyz;
            out.tangent = float4((scn_node.modelViewTransform * float4(_geometry.tangent.xyz, 0.0)).xyz, _geometry.tangent.w);
            out.color = _geometry.color;
            out.texcoord0 = _geometry.texcoords[0];
            out.fragmentPosition = scn_node.modelViewProjectionTransform * _geometry.position;
            return out;
        }

        """)

        // The fragment function.
        host("""
        fragment float4 scn_fragment(scn_varyings in [[stage_in]],
                                     bool scn_frontFacing [[front_facing]],
                                     constant SCNSceneBuffer &scn_frame [[buffer(\(frameBufferIndex))]],
                                     constant SCNNodeBuffer &scn_node [[buffer(\(nodeBufferIndex))]],
                                     constant SCNMaterialBuffer &scn_material [[buffer(\(materialBufferIndex))]]
        """)
        if fragmentReadsArguments {
            host("                             , constant scn_modifier_arguments &scn_arguments [[buffer(\(argumentsBufferIndex))]]")
        }
        host("                             ) {")
        host("""
            SCNShaderSurface _surface;
            _surface.position = in.position;
            _surface.view = float3(0.0, 0.0, 1.0);
            if (scn_frame.scn_isPerspective > 0.5) {
                _surface.view = normalize(-in.position);
            }
        """)
        if inputs.normal {
            host("""
                float3 scn_normal = in.normal;
                float scn_normalLength = length(scn_normal);
                if (scn_normalLength > 0.0) {
                    scn_normal = scn_normal / scn_normalLength;
                } else {
                    scn_normal = float3(0.0, 0.0, 1.0);
                }
                if (!scn_frontFacing) {
                    scn_normal = -scn_normal;
                }
            """)
        } else {
            // No normals: the face's own, which always faces the viewer.
            host("""
                float3 scn_normal = cross(dfdy(in.position), dfdx(in.position));
                float scn_normalLength = length(scn_normal);
                if (scn_normalLength > 0.0) {
                    scn_normal = scn_normal / scn_normalLength;
                } else {
                    scn_normal = float3(0.0, 0.0, 1.0);
                }
            """)
        }
        host("""
            _surface.normal = scn_normal;
            _surface.geometryNormal = scn_normal;
            _surface.normalTS = float3(0.0, 0.0, 1.0);
            _surface.tangent = in.tangent.xyz;
            _surface.bitangent = cross(scn_normal, in.tangent.xyz);
            _surface.diffuse = scn_material.diffuse * in.color;
            _surface.ambient = mix(scn_material.ambient, _surface.diffuse, scn_material.locksAmbientWithDiffuse);
            _surface.specular = scn_material.specular;
            _surface.emission = scn_material.emission;
            _surface.selfIllumination = scn_material.selfIllumination;
            _surface.multiply = scn_material.multiply;
            _surface.transparent = scn_material.transparent;
            _surface.reflective = scn_material.reflective;
            _surface.metalness = scn_material.metalness;
            _surface.roughness = scn_material.roughness;
            _surface.shininess = scn_material.shininess;
            _surface.fresnel = scn_material.fresnelExponent;
            _surface.ambientOcclusion = 1.0;
            _surface.ambientTexcoord = in.texcoord0;
            _surface.diffuseTexcoord = in.texcoord0;
            _surface.specularTexcoord = in.texcoord0;
            _surface.emissionTexcoord = in.texcoord0;
            _surface.selfIlluminationTexcoord = in.texcoord0;
            _surface.multiplyTexcoord = in.texcoord0;
            _surface.transparentTexcoord = in.texcoord0;
            _surface.metalnessTexcoord = in.texcoord0;
            _surface.roughnessTexcoord = in.texcoord0;
        """)
        bodies(.surface)
        host("    SCNShaderOutput _output;")
        host(lightingCode(key.lighting))
        host("""
            float scn_opacity = _surface.diffuse.a * _surface.transparent.a * scn_material.transparency;
            _output.color = float4(scn_color * scn_opacity, scn_opacity);
        """)
        bodies(.fragment)
        host("    return _output.color;")
        host("}")

        return SurfaceProgramSource(source: lines.joined(separator: "\n") + "\n", origins: origins, arguments: argumentsLayout,
                                    argumentsFromGeometry: fromGeometry, vertexReadsArguments: vertexReadsArguments,
                                    fragmentReadsArguments: fragmentReadsArguments, transparency: transparency)
    }

    /// The lighting of one model, ending with the lit colour in `scn_color`,
    /// not yet multiplied by opacity.
    ///
    /// - constant: the diffuse colour, unaffected by lights, times multiply,
    ///   plus emission.
    /// - physicallyBased: ambient lights light the base colour (less what
    ///   metalness takes) and a specular colour of F0; directional and omni
    ///   lights by Cook-Torrance with a GGX distribution, Smith-Schlick
    ///   geometry and Schlick's Fresnel term, scaled by π so that a white
    ///   matte surface facing a light of 1000 lumens shows the light's
    ///   colour. Then multiply, then emission. No environment.
    /// - lambert, blinn, phong: Apple's documented formulas, ambient × ambient
    ///   light + diffuse × N·L per light (+ specular × (N·H)^shininess or
    ///   (R·V)^shininess), then multiply, then emission.
    private static func lightingCode(_ lighting: SurfaceLighting) -> String {
        if lighting == .constant {
            return "    float3 scn_color = _surface.diffuse.rgb * _surface.multiply.rgb + _surface.emission.rgb;"
        }
        var code = """
            float3 scn_N = _surface.normal;
            float3 scn_V = _surface.view;
            float scn_NdotV = max(dot(scn_N, scn_V), 0.0001);

        """
        switch lighting {
        case .physicallyBased:
            code += """
                float scn_metal = saturate(_surface.metalness);
                float scn_rough = clamp(_surface.roughness, 0.03, 1.0);
                float scn_alpha = scn_rough * scn_rough;
                float scn_alpha2 = scn_alpha * scn_alpha;
                float3 scn_F0 = mix(float3(0.04, 0.04, 0.04), _surface.diffuse.rgb, scn_metal);
                float3 scn_diffuseColor = _surface.diffuse.rgb * (1.0 - scn_metal);
                float scn_k = (scn_rough + 1.0) * (scn_rough + 1.0) / 8.0;
                float3 scn_color = scn_node.scn_ambient.rgb * (scn_diffuseColor + scn_F0) * _surface.ambientOcclusion;

            """
        default:
            code += """
                float3 scn_color = scn_node.scn_ambient.rgb * _surface.ambient.rgb;
                float3 scn_specularSum = float3(0.0, 0.0, 0.0);
                float3 scn_diffuseSum = float3(0.0, 0.0, 0.0);

            """
        }
        code += """
            for (int scn_i = 0; scn_i < 8; ++scn_i) {
                if (scn_i >= scn_frame.scn_lightCount) {
                    break;
                }
                if (((scn_node.scn_lightMask >> uint(scn_i)) & 1u) == 0u) {
                    continue;
                }
                float4 scn_vector = scn_frame.scn_lightVector[scn_i];
                float3 scn_L = scn_vector.xyz;
                float scn_falloff = 1.0;
                if (scn_vector.w > 0.5) {
                    float3 scn_toLight = scn_vector.xyz - _surface.position;
                    float scn_distance = length(scn_toLight);
                    scn_L = scn_toLight / max(scn_distance, 0.000001);
                    float4 scn_attenuation = scn_frame.scn_lightAttenuation[scn_i];
                    if (scn_attenuation.w > 0.5) {
                        float scn_span = max(scn_attenuation.y - scn_attenuation.x, 0.000001);
                        float scn_t = saturate((scn_attenuation.y - scn_distance) / scn_span);
                        scn_falloff = exp2(log2(max(scn_t, 0.0000001)) * scn_attenuation.z);
                        if (scn_t <= 0.0) {
                            scn_falloff = 0.0;
                        }
                    }
                }
                float scn_NdotL = dot(scn_N, scn_L);
                if (scn_NdotL <= 0.0) {
                    continue;
                }
                float3 scn_radiance = scn_frame.scn_lightColor[scn_i].rgb * scn_falloff;

        """
        switch lighting {
        case .physicallyBased:
            code += """
                    float3 scn_H = normalize(scn_L + scn_V);
                    float scn_NdotH = max(dot(scn_N, scn_H), 0.0);
                    float scn_VdotH = max(dot(scn_V, scn_H), 0.0);
                    float scn_d = scn_NdotH * scn_NdotH * (scn_alpha2 - 1.0) + 1.0;
                    float scn_D = scn_alpha2 / (3.14159265 * scn_d * scn_d);
                    float scn_G = (scn_NdotL / (scn_NdotL * (1.0 - scn_k) + scn_k))
                        * (scn_NdotV / (scn_NdotV * (1.0 - scn_k) + scn_k));
                    float scn_f = 1.0 - scn_VdotH;
                    float scn_f2 = scn_f * scn_f;
                    float3 scn_F = scn_F0 + (float3(1.0, 1.0, 1.0) - scn_F0) * (scn_f2 * scn_f2 * scn_f);
                    float3 scn_specular = scn_F * (scn_D * scn_G / (4.0 * scn_NdotL * scn_NdotV));
                    scn_color += (scn_diffuseColor * (float3(1.0, 1.0, 1.0) - scn_F) + 3.14159265 * scn_specular)
                        * scn_radiance * scn_NdotL;
                }
                scn_color = scn_color * _surface.multiply.rgb + _surface.emission.rgb;
            """
        case .lambert:
            code += """
                    scn_diffuseSum += scn_radiance * scn_NdotL;
                }
                scn_color = (scn_color + _surface.diffuse.rgb * scn_diffuseSum) * _surface.multiply.rgb + _surface.emission.rgb;
            """
        case .blinn, .phong:
            let specularTerm = lighting == .blinn
                ? "max(dot(scn_N, normalize(scn_L + scn_V)), 0.0)"
                : "max(dot(reflect(-scn_L, scn_N), scn_V), 0.0)"
            code += """
                    scn_diffuseSum += scn_radiance * scn_NdotL;
                    float scn_base = \(specularTerm);
                    if (scn_base > 0.0) {
                        scn_specularSum += scn_radiance * exp2(log2(scn_base) * max(_surface.shininess, 0.0001));
                    }
                }
                scn_color = (scn_color + _surface.diffuse.rgb * scn_diffuseSum + _surface.specular.rgb * scn_specularSum)
                    * _surface.multiply.rgb + _surface.emission.rgb;
            """
        case .constant:
            break
        }
        return code
    }

    /// A Metal compile error's message with the line of a modifier's snippet
    /// in place of the line of the generated source, when it came from one.
    static func describe(_ error: Error, in source: SurfaceProgramSource) -> String {
        if let error = error as? TranslationError {
            return "\(error.origin ?? "SceneKit surface shader"):\(error.location.line): \(error.message)"
        }
        let message = (error as NSError).localizedDescription
        // "program_source:LINE:COLUMN: error: …" from the Metal shim.
        guard let range = message.range(of: "program_source:") else { return message }
        let after = message[range.upperBound...]
        let digits = after.prefix { $0.isNumber }
        guard let line = Int(digits), source.origins.indices.contains(line - 1) else { return message }
        let rest = after.dropFirst(digits.count).drop { $0.isNumber || $0 == ":" }
        if let origin = source.origins[line - 1] {
            return "\(origin.piece), line \(origin.line):\(rest)"
        }
        return "SceneKit surface shader, line \(line):\(rest)"
    }
}
