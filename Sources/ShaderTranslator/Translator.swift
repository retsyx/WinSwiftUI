// The public face of the translator: Metal Shading Language source in, one
// self-contained HLSL shader per entry point out, with the facts the Metal
// layer needs to bind resources to it.

/// One resource an entry point reads, and where Direct3D expects it.
public struct ShaderBinding: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// `constant T &` with `[[buffer(n)]]`: a constant buffer. The layout
        /// is Metal's, which is what the app's Swift struct has.
        case constantBuffer(BufferLayout)
        /// `const device T *` with `[[buffer(n)]]`: a buffer the shader
        /// indexes itself (vertex pulling). Bound as a shader resource view of
        /// a structured buffer with this element stride.
        case structuredBuffer(elementType: String, stride: Int)
        /// `texture2d<T>` with `[[texture(n)]]`.
        case texture2D(elementType: String)
        /// `sampler` with `[[sampler(n)]]`.
        case sampler
    }

    /// The Metal parameter's name.
    public var name: String
    public var kind: Kind
    /// `n` in `[[buffer(n)]]` or `[[texture(n)]]`.
    public var metalIndex: Int
    /// The HLSL register, such as `b1`, `t0` or `t96`.
    public var register: String

    public init(name: String, kind: Kind, metalIndex: Int, register: String) {
        self.name = name
        self.kind = kind
        self.metalIndex = metalIndex
        self.register = register
    }

    /// The register's slot number: 1 for `b1`, 96 for `t96`.
    public var slot: Int { Int(register.dropFirst()) ?? -1 }
}

/// One value crossing a stage boundary.
public struct StageField: Equatable, Sendable {
    /// The Metal member or parameter name.
    public var name: String
    /// The Metal type.
    public var type: String
    /// The HLSL semantic, such as `SV_Position`, `TEXCOORD0` or `ATTRIBUTE2`.
    public var semantic: String

    public init(name: String, type: String, semantic: String) {
        self.name = name
        self.type = type
        self.semantic = semantic
    }
}

/// A translated vertex or fragment function.
public struct TranslatedEntryPoint: Sendable {
    /// The Metal function name.
    public var name: String
    public var stage: ShaderStage
    /// The HLSL function to compile.
    public var hlslEntryPoint: String
    /// The whole HLSL shader. It contains only what this entry point reaches.
    public var hlsl: String
    public var bindings: [ShaderBinding]
    public var inputs: [StageField]
    public var outputs: [StageField]
    /// Set when the vertex function writes `[[point_size]]`. Direct3D 11 has
    /// no point size: the value travels as `PSIZE`, after the position where
    /// no fragment input reaches it, and the Metal layer expands points to
    /// squares with `pointExpansion`. The value is the member name.
    public var pointSizeMember: String?

    /// With `pointSizeMember`, a geometry shader (profile `gs_5_0`, entry
    /// point `ShaderTranslator.pointExpansionEntryPoint`) that turns each
    /// point into a square of its size in pixels. Its constant buffer `b0`
    /// holds the size of one pixel in normalized device coordinates, as a
    /// `float2`: (2 / viewport width, 2 / viewport height).
    public var pointExpansion: String?

    public var needsPointExpansion: Bool { pointSizeMember != nil }

    /// Set when the function reads `[[vertex_id]]`. Metal counts vertex ids
    /// from the draw's first vertex and Direct3D from 0, so the Metal layer
    /// binds a raw buffer holding the first vertex, as a `uint`, at shader
    /// resource register `ShaderTranslator.drawParametersRegister` for draws
    /// that do not start at 0. Unbound, it reads as 0.
    public var usesDrawParameters: Bool = false

    /// The `fxc`/`D3DCompile` target profile.
    public var profile: String { stage == .vertex ? "vs_5_0" : "ps_5_0" }

    public func binding(named name: String) -> ShaderBinding? { bindings.first { $0.name == name } }
}

/// The result of translating one Metal source string: the counterpart of an
/// `MTLLibrary` made with `makeLibrary(source:)`.
public struct ShaderLibrary: Sendable {
    public var entryPoints: [TranslatedEntryPoint]
    /// Metal's layout of every struct in the source, by name.
    public var structLayouts: [String: BufferLayout]

    public func entryPoint(named name: String) -> TranslatedEntryPoint? {
        entryPoints.first { $0.name == name }
    }
}

public enum ShaderTranslator {
    /// Shader resource registers for buffers start here, above any texture
    /// index: `[[buffer(n)]]` read through a pointer is register `t(96 + n)`.
    public static let bufferResourceRegisterBase = 96

    /// Direct3D 11 has 14 constant-buffer slots per stage.
    public static let constantBufferSlotCount = 14

    /// Direct3D 11 has 16 sampler slots per stage; Metal's sampler indices
    /// 0 to 15 are registers `s0` to `s15`.
    public static let samplerSlotCount = 16

    /// The shader resource register of the draw parameters a vertex function
    /// that reads `[[vertex_id]]` takes: the last of Direct3D 11's 128, above
    /// every texture and buffer index.
    public static let drawParametersRegister = 127

    /// The entry point of `TranslatedEntryPoint.pointExpansion`.
    public static let pointExpansionEntryPoint = "mtl_expand_points"

    /// Translates every vertex and fragment function in `source`.
    /// Throws `TranslationError` on anything outside the supported subset.
    public static func translate(_ source: String) throws -> ShaderLibrary {
        let unit = try Parser.parse(source)
        let sema = try Sema.analyze(unit)
        var entryPoints: [TranslatedEntryPoint] = []
        let identifiers = try Lexer.tokenize(source).compactMap { token -> String? in
            if case .identifier(let name) = token.kind { return name } else { return nil }
        }
        for function in sema.functions where function.stage != nil {
            let emitter = HLSLEmitter(sema: sema, entry: function, sourceIdentifiers: Set(identifiers))
            entryPoints.append(try emitter.translate())
        }
        var layouts: [String: BufferLayout] = [:]
        for info in sema.structOrder {
            // A struct holding something that cannot live in a buffer simply has no layout.
            if let layout = try? sema.layouts.layout(ofStruct: info.name, at: info.location) {
                layouts[info.name] = layout
            }
        }
        return ShaderLibrary(entryPoints: entryPoints, structLayouts: layouts)
    }

    /// Checks that `fragment` can be fed by `vertex` as translated. Returns
    /// one message per problem; an empty array means the pair links.
    ///
    /// Metal matches a fragment input to a vertex output by member name.
    /// Each entry point is translated on its own here, with varyings numbered
    /// `TEXCOORDn` in declaration order, so the pair is right only when every
    /// fragment input meets the vertex output of the same name at the same
    /// semantic: when the fragment's varyings are a leading run of the
    /// vertex's. The Metal layer calls this when it builds a pipeline state,
    /// so that a pair outside that rule is an error and not wrong pixels.
    public static func linkErrors(vertex: TranslatedEntryPoint, fragment: TranslatedEntryPoint) -> [String] {
        guard vertex.stage == .vertex else { return ["'\(vertex.name)' is not a vertex function"] }
        guard fragment.stage == .fragment else { return ["'\(fragment.name)' is not a fragment function"] }
        var problems: [String] = []
        for input in fragment.inputs where input.semantic.hasPrefix("TEXCOORD") {
            guard let output = vertex.outputs.first(where: { $0.semantic == input.semantic }) else {
                problems.append("fragment input '\(input.name)' (\(input.semantic)) of '\(fragment.name)' has no counterpart in the output of '\(vertex.name)'")
                continue
            }
            if output.name != input.name || output.type != input.type {
                problems.append("fragment input '\(input.type) \(input.name)' of '\(fragment.name)' would receive '\(output.type) \(output.name)' from '\(vertex.name)': both are \(input.semantic)")
            }
        }
        return problems
    }
}
