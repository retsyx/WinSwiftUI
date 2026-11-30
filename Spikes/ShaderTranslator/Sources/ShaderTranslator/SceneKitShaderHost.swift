// SceneKit shader modifiers.
//
// A modifier is a snippet of Metal Shading Language that SceneKit splices
// into its own shader. This file holds a minimal stand-in for that shader,
// written in the same language, and the splicer. The spliced result is
// ordinary Metal source and goes through the one translator.

/// Where in SceneKit's shader a modifier runs.
public enum ShaderModifierEntryPoint: String, Sendable, Hashable, CaseIterable {
    case geometry, surface, fragment
}

/// A `#pragma arguments` or `#pragma varyings` declaration.
public struct ShaderModifierDeclaration: Equatable, Sendable {
    public var type: String
    public var name: String
    /// Line in the snippet, 1-based.
    public var line: Int
}

/// A modifier taken apart at its pragmas.
public struct ShaderModifier: Equatable, Sendable {
    public enum Transparency: String, Sendable { case opaque, transparent }

    public var arguments: [ShaderModifierDeclaration] = []
    public var varyings: [ShaderModifierDeclaration] = []
    /// The statements after `#pragma body`, with the snippet line of each.
    public var body: [(text: String, line: Int)] = []
    /// `#pragma opaque` or `#pragma transparent`, if present. It changes
    /// blending, not the shader text, so it is only reported.
    public var transparency: Transparency?

    public static func == (a: ShaderModifier, b: ShaderModifier) -> Bool {
        a.arguments == b.arguments && a.varyings == b.varyings && a.transparency == b.transparency
            && a.body.map(\.text) == b.body.map(\.text) && a.body.map(\.line) == b.body.map(\.line)
    }

    /// Splits a snippet into its sections. `piece` names it in errors.
    public static func parse(_ source: String, piece: String = "shader modifier") throws -> ShaderModifier {
        enum Section { case preamble, arguments, varyings, body }
        var modifier = ShaderModifier()
        var section = Section.preamble
        var sawBody = false
        var preamble: [(text: String, line: Int)] = []
        let lines = source.sourceLines
        var declarationLines: [Section: [String]] = [.arguments: [], .varyings: []]

        for (index, raw) in lines.enumerated() {
            let lineNumber = index + 1
            let location = SourceLocation(line: lineNumber, column: 1)
            let trimmed = raw.trimmingBlanks
            var consumed = false
            if trimmed.hasPrefix("#") {
                let words = trimmed.dropFirst().split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard words.first == "pragma", words.count == 2 else {
                    throw TranslationError("unsupported preprocessor directive '\(trimmed)'", at: location, origin: piece)
                }
                switch words[1] {
                case "arguments": section = .arguments
                case "varyings": section = .varyings
                case "body":
                    section = .body
                    sawBody = true
                case "opaque": modifier.transparency = .opaque
                case "transparent": modifier.transparency = .transparent
                default:
                    throw TranslationError("unknown pragma '\(words[1])'", at: location, origin: piece)
                }
                consumed = true
            }
            // Keep one entry per source line so that token locations stay true.
            for key in [Section.arguments, .varyings] {
                declarationLines[key]!.append(!consumed && section == key ? String(raw) : "")
            }
            if consumed { continue }
            switch section {
            case .preamble: preamble.append((String(raw), lineNumber))
            case .body: modifier.body.append((String(raw), lineNumber))
            case .arguments, .varyings: break
            }
        }

        if sawBody {
            // Text before any pragma would be global declarations, which SceneKit allows and this subset does not.
            if let stray = preamble.first(where: { !$0.text.trimmingBlanks.isEmpty }) {
                throw TranslationError("declarations before '#pragma body' are not supported",
                                       at: SourceLocation(line: stray.line, column: 1), origin: piece)
            }
        } else {
            guard declarationLines.values.allSatisfy({ $0.allSatisfy(\.isEmpty) }) else {
                throw TranslationError("a modifier with '#pragma arguments' or '#pragma varyings' needs '#pragma body'",
                                       at: SourceLocation(line: 1, column: 1), origin: piece)
            }
            modifier.body = preamble
        }
        modifier.arguments = try declarations(in: declarationLines[.arguments]!, what: "argument", piece: piece)
        modifier.varyings = try declarations(in: declarationLines[.varyings]!, what: "varying", piece: piece)
        return modifier
    }

    /// Parses `type name;` declarations, several names per type allowed.
    private static func declarations(in lines: [String], what: String, piece: String) throws -> [ShaderModifierDeclaration] {
        let tokens: [Token]
        do {
            tokens = try Lexer.tokenize(lines.joined(separator: "\n"))
        } catch var error as TranslationError {
            error.origin = piece
            throw error
        }
        var result: [ShaderModifierDeclaration] = []
        var position = 0
        func fail(_ message: String, _ token: Token) -> TranslationError {
            TranslationError(message, at: token.location, origin: piece)
        }
        while tokens[position].kind != .endOfFile {
            guard case .identifier(let typeName) = tokens[position].kind else {
                throw fail("expected a type in \(what) declaration but found '\(tokens[position].text)'", tokens[position])
            }
            guard let type = MSLType.builtin(named: typeName), type.isNumeric else {
                throw fail("unsupported \(what) type '\(typeName)'", tokens[position])
            }
            position += 1
            while true {
                guard case .identifier(let name) = tokens[position].kind else {
                    throw fail("expected a name in \(what) declaration but found '\(tokens[position].text)'", tokens[position])
                }
                if result.contains(where: { $0.name == name }) { throw fail("duplicate \(what) '\(name)'", tokens[position]) }
                result.append(ShaderModifierDeclaration(type: typeName, name: name, line: tokens[position].location.line))
                position += 1
                if tokens[position].kind == .punctuator(",") {
                    position += 1
                    continue
                }
                guard tokens[position].kind == .punctuator(";") else {
                    throw fail("unsupported \(what) declaration: expected ';' but found '\(tokens[position].text)'", tokens[position])
                }
                position += 1
                break
            }
        }
        return result
    }
}

/// The spliced Metal source, and which snippet each of its lines came from.
public struct SplicedShader: Sendable {
    public var source: String
    public var modifiers: [ShaderModifierEntryPoint: ShaderModifier]
    /// For each line of `source` (index 0 is line 1): the snippet and line it
    /// came from, or nil for a line of the host shader.
    public var origins: [(entryPoint: ShaderModifierEntryPoint, line: Int)?]
    /// All modifier arguments, in the order they sit in the uniform struct.
    public var arguments: [ShaderModifierDeclaration]

    public var hasArguments: Bool { !arguments.isEmpty }
}

/// A material's shader after its modifiers are spliced in and translated.
public struct SceneKitProgram: Sendable {
    public var spliced: SplicedShader
    public var vertex: TranslatedEntryPoint
    public var fragment: TranslatedEntryPoint
    /// Metal's layout of the struct holding the modifier arguments, which the
    /// SceneKit layer fills from `setValue(_:forKey:)`. Nil without arguments.
    public var argumentsLayout: BufferLayout?
}

public enum SceneKitShaderHost {
    public static let vertexFunction = "scn_vertex"
    public static let fragmentFunction = "scn_fragment"
    public static let argumentsStruct = "scn_modifier_arguments"
    /// Buffer indices of the host's own data.
    public static let frameBufferIndex = 0
    public static let nodeBufferIndex = 1
    public static let argumentsBufferIndex = 2

    /// The stand-in for SceneKit's shader. Lines starting `//@` are splice
    /// points. Lighting is a stub: one light at the camera.
    ///
    /// The structures are written from Apple's documentation of
    /// `SCNShadable`, with the members LAD's modifiers use. `inverseResolution`
    /// and `viewportSize` are not in that documentation; LAD reads them.
    public static let template = """
    #include <metal_stdlib>
    using namespace metal;

    struct SCNSceneBuffer {
        float4x4 viewTransform;
        float4x4 inverseViewTransform;
        float4x4 projectionTransform;
        float4x4 viewProjectionTransform;
        float4 ambientLightingColor;
        float4 fogColor;
        float3 fogParameters;
        float2 inverseResolution;
        float4 viewportSize;
        float time;
        float sinTime;
        float cosTime;
        float random01;
    };

    struct SCNNodeBuffer {
        float4x4 modelTransform;
        float4x4 inverseModelTransform;
        float4x4 modelViewTransform;
        float4x4 inverseModelViewTransform;
        float4x4 normalTransform;
        float4x4 modelViewProjectionTransform;
        float4x4 inverseModelViewProjectionTransform;
        float2x3 boundingBox;
        float2x3 worldBoundingBox;
    };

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
        float3 tangent;
        float3 bitangent;
        float4 ambient;
        float4 diffuse;
        float4 specular;
        float4 emission;
        float4 multiply;
        float4 transparent;
        float4 reflective;
        float metalness;
        float roughness;
        float shininess;
        float fresnel;
        float ambientOcclusion;
    };

    struct SCNShaderOutput {
        float4 color;
    };

    //@arguments-struct

    struct scn_vertex_input {
        float3 position [[attribute(0)]];
        float3 normal [[attribute(1)]];
        float4 tangent [[attribute(2)]];
        float4 color [[attribute(3)]];
        float2 texcoord0 [[attribute(4)]];
        float2 texcoord1 [[attribute(5)]];
        float2 texcoord2 [[attribute(6)]];
        float2 texcoord3 [[attribute(7)]];
    };

    struct scn_varyings {
        float4 fragmentPosition [[position]];
        float3 position;
        float3 normal;
        float3 tangent;
        float4 color;
        float2 texcoord0;
        //@varyings
    };

    vertex scn_varyings scn_vertex(scn_vertex_input in [[stage_in]],
                                   constant SCNSceneBuffer &scn_frame [[buffer(0)]],
                                   constant SCNNodeBuffer &scn_node [[buffer(1)]]
                                   //@vertex-arguments
                                   ) {
        scn_varyings out;
        //@varyings-init
        SCNShaderGeometry _geometry;
        _geometry.position = float4(in.position, 1.0);
        _geometry.normal = in.normal;
        _geometry.tangent = in.tangent;
        _geometry.color = in.color;
        _geometry.texcoords[0] = in.texcoord0;
        _geometry.texcoords[1] = in.texcoord1;
        _geometry.texcoords[2] = in.texcoord2;
        _geometry.texcoords[3] = in.texcoord3;
        for (int unused = 4; unused < 8; ++unused) { _geometry.texcoords[unused] = float2(0.0); }
        //@geometry
        out.position = (scn_node.modelViewTransform * _geometry.position).xyz;
        out.normal = (scn_node.normalTransform * float4(_geometry.normal, 0.0)).xyz;
        out.tangent = (scn_node.modelViewTransform * float4(_geometry.tangent.xyz, 0.0)).xyz;
        out.color = _geometry.color;
        out.texcoord0 = _geometry.texcoords[0];
        out.fragmentPosition = scn_node.modelViewProjectionTransform * _geometry.position;
        return out;
    }

    fragment float4 scn_fragment(scn_varyings in [[stage_in]],
                                 constant SCNSceneBuffer &scn_frame [[buffer(0)]],
                                 constant SCNNodeBuffer &scn_node [[buffer(1)]]
                                 //@fragment-arguments
                                 ) {
        SCNShaderSurface _surface;
        _surface.position = in.position;
        _surface.view = normalize(-in.position);
        _surface.normal = normalize(in.normal);
        _surface.geometryNormal = _surface.normal;
        _surface.tangent = in.tangent;
        _surface.bitangent = cross(_surface.normal, _surface.tangent);
        _surface.ambient = float4(1.0);
        _surface.diffuse = in.color;
        _surface.specular = float4(0.0);
        _surface.emission = float4(0.0);
        _surface.multiply = float4(1.0);
        _surface.transparent = float4(1.0);
        _surface.reflective = float4(0.0);
        _surface.metalness = 0.0;
        _surface.roughness = 0.5;
        _surface.shininess = 1.0;
        _surface.fresnel = 0.0;
        _surface.ambientOcclusion = 1.0;
        //@surface
        SCNShaderOutput _output;
        float scn_headlight = saturate(dot(_surface.normal, _surface.view));
        float3 scn_lit = _surface.diffuse.rgb * (scn_frame.ambientLightingColor.rgb * _surface.ambient.rgb + scn_headlight);
        _output.color = float4(scn_lit * _surface.multiply.rgb + _surface.emission.rgb, _surface.diffuse.a);
        //@fragment
        return _output.color;
    }
    """

    /// Splices the modifiers into the host shader.
    ///
    /// - Arguments of all modifiers become members of one uniform struct,
    ///   bound at `[[buffer(2)]]` in the stages that use it. Inside a body an
    ///   argument is a local of the same name, so the snippet reads it bare.
    /// - Varyings become members of the stage interface struct: `out.name`
    ///   in the geometry modifier, `in.name` in the surface and fragment ones.
    /// - Each body goes in a block of its own at its splice point.
    public static func splice(modifiers sources: [ShaderModifierEntryPoint: String]) throws -> SplicedShader {
        var modifiers: [ShaderModifierEntryPoint: ShaderModifier] = [:]
        var arguments: [ShaderModifierDeclaration] = []
        var argumentOwner: [String: ShaderModifierEntryPoint] = [:]
        var varyings: [(declaration: ShaderModifierDeclaration, owner: ShaderModifierEntryPoint)] = []

        for entryPoint in ShaderModifierEntryPoint.allCases {
            guard let source = sources[entryPoint] else { continue }
            let piece = "\(entryPoint.rawValue) shader modifier"
            let modifier = try ShaderModifier.parse(source, piece: piece)
            modifiers[entryPoint] = modifier
            for argument in modifier.arguments {
                if let existing = arguments.first(where: { $0.name == argument.name }) {
                    // Two modifiers of one material may name the same uniform.
                    guard existing.type == argument.type else {
                        throw TranslationError("argument '\(argument.name)' is declared '\(argument.type)' here and '\(existing.type)' in the \(argumentOwner[argument.name]!.rawValue) modifier",
                                               at: SourceLocation(line: argument.line, column: 1), origin: piece)
                    }
                } else {
                    arguments.append(argument)
                    argumentOwner[argument.name] = entryPoint
                }
            }
            for varying in modifier.varyings {
                if let existing = varyings.first(where: { $0.declaration.name == varying.name }) {
                    guard existing.declaration.type == varying.type else {
                        throw TranslationError("varying '\(varying.name)' is declared '\(varying.type)' here and '\(existing.declaration.type)' in the \(existing.owner.rawValue) modifier",
                                               at: SourceLocation(line: varying.line, column: 1), origin: piece)
                    }
                } else {
                    varyings.append((varying, entryPoint))
                }
            }
        }

        var lines: [String] = []
        var origins: [(entryPoint: ShaderModifierEntryPoint, line: Int)?] = []
        func host(_ text: String) {
            lines.append(text)
            origins.append(nil)
        }
        func snippet(_ text: String, _ entryPoint: ShaderModifierEntryPoint, _ line: Int) {
            lines.append(text)
            origins.append((entryPoint, line))
        }
        func body(_ entryPoint: ShaderModifierEntryPoint) {
            guard let modifier = modifiers[entryPoint] else { return }
            host("    {")
            for argument in modifier.arguments {
                snippet("        \(argument.type) \(argument.name) = scn_arguments.\(argument.name);", entryPoint, argument.line)
            }
            for line in modifier.body { snippet("        " + line.text, entryPoint, line.line) }
            host("    }")
        }
        func argumentsParameter(for entryPoints: [ShaderModifierEntryPoint]) {
            guard entryPoints.contains(where: { !(modifiers[$0]?.arguments.isEmpty ?? true) }) else { return }
            host("    , constant \(argumentsStruct) &scn_arguments [[buffer(\(argumentsBufferIndex))]]")
        }

        for templateLine in template.sourceLines {
            let trimmed = templateLine.trimmingBlanks
            guard trimmed.hasPrefix("//@") else {
                host(templateLine)
                continue
            }
            switch trimmed.dropFirst(3) {
            case "arguments-struct":
                guard !arguments.isEmpty else { break }
                host("struct \(argumentsStruct) {")
                for argument in arguments {
                    snippet("    \(argument.type) \(argument.name);", argumentOwner[argument.name]!, argument.line)
                }
                host("};")
            case "varyings":
                for varying in varyings {
                    snippet("    \(varying.declaration.type) \(varying.declaration.name);", varying.owner, varying.declaration.line)
                }
            case "varyings-init":
                // HLSL insists that every output is written on every path.
                for varying in varyings {
                    snippet("    out.\(varying.declaration.name) = \(varying.declaration.type)(0);", varying.owner, varying.declaration.line)
                }
            case "vertex-arguments": argumentsParameter(for: [.geometry])
            case "fragment-arguments": argumentsParameter(for: [.surface, .fragment])
            case "geometry": body(.geometry)
            case "surface": body(.surface)
            case "fragment": body(.fragment)
            default: fatalError("unknown splice point \(trimmed)")
            }
        }
        return SplicedShader(source: lines.joined(separator: "\n") + "\n", modifiers: modifiers, origins: origins,
                             arguments: arguments)
    }

    /// Splices and translates. An error inside a snippet is reported against
    /// the snippet's own line numbers.
    public static func translate(modifiers sources: [ShaderModifierEntryPoint: String]) throws -> SceneKitProgram {
        let spliced = try splice(modifiers: sources)
        let library: ShaderLibrary
        do {
            library = try ShaderTranslator.translate(spliced.source)
        } catch var error as TranslationError {
            let index = error.location.line - 1
            if spliced.origins.indices.contains(index), let origin = spliced.origins[index] {
                error.origin = "\(origin.entryPoint.rawValue) shader modifier"
                error.location = SourceLocation(line: origin.line, column: max(1, error.location.column - 8))
            } else {
                error.origin = "SceneKit host shader"
            }
            throw error
        }
        guard let vertex = library.entryPoint(named: vertexFunction), let fragment = library.entryPoint(named: fragmentFunction) else {
            fatalError("the host shader lost an entry point")
        }
        return SceneKitProgram(spliced: spliced, vertex: vertex, fragment: fragment,
                               argumentsLayout: library.structLayouts[argumentsStruct])
    }
}
