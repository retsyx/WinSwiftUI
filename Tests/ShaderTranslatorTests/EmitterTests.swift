import XCTest
@testable import WSUShaderTranslator

/// What the HLSL looks like, and what the translator reports beside it.
final class EmitterTests: XCTestCase {
    /// Translates a fragment function with this body and returns the body's HLSL lines.
    private func body(_ statements: String, prelude: String = "") throws -> [String] {
        let source = """
            \(prelude)
            struct U { float4x4 m; float4x4 n; float4 v; float3x3 r; float f; int i; };
            fragment float4 probe(constant U &u [[buffer(0)]], texture2d<float, access::read> tex [[texture(0)]]) {
            \(statements)
            }
            """
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "probe"))
        let lines = entry.hlsl.split(whereSeparator: \.isNewline).map(String.init)
        let start = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("float4 mtl_probe(") })
        let end = try XCTUnwrap(lines[start...].firstIndex(of: "}"))
        return lines[(start + 1)..<end].map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func line(_ statement: String) throws -> String {
        try XCTUnwrap(try body(statement + "\nreturn float4(0.0);").first)
    }

    // MARK: Matrices

    func testMatrixProductsBecomeMulWithOperandsReversed() throws {
        XCTAssertEqual(try line("float4 a = u.m * u.v;"), "float4 a = mul(u.v, u.m);")
        XCTAssertEqual(try line("float4 a = u.v * u.m;"), "float4 a = mul(u.m, u.v);")
        XCTAssertEqual(try line("float4x4 a = u.m * u.n;"), "float4x4 a = mul(u.n, u.m);")
        XCTAssertEqual(try line("float4 a = u.m * u.n * u.v;"), "float4 a = mul(u.v, mul(u.n, u.m));")
        XCTAssertEqual(try line("float4 a = u.m * (u.n * u.v);"), "float4 a = mul(mul(u.v, u.n), u.m);")
        XCTAssertEqual(try line("float3 a = (u.m * u.v).xyz;"), "float3 a = mul(u.v, u.m).xyz;")
        XCTAssertEqual(try line("float3 a = u.r * u.v.xyz;"), "float3 a = mul(u.v.xyz, u.r);")
        XCTAssertEqual(try line("float4 a = transpose(u.m) * u.v;"), "float4 a = mul(u.v, transpose(u.m));")
    }

    func testMatrixOperationsThatStayAsWritten() throws {
        XCTAssertEqual(try line("float4x4 a = u.m * u.f;"), "float4x4 a = u.m * u.f;")
        XCTAssertEqual(try line("float4x4 a = 2.0 * u.m;"), "float4x4 a = 2.0 * u.m;")
        XCTAssertEqual(try line("float4x4 a = u.m + u.n;"), "float4x4 a = u.m + u.n;")
        XCTAssertEqual(try line("float4 a = u.m[1];"), "float4 a = u.m[1];")
        XCTAssertEqual(try line("float a = u.m[2][3];"), "float a = u.m[2][3];")
        XCTAssertEqual(try line("float4x4 a = float4x4(u.m[3], u.m[2], u.m[1], u.m[0]);"), "float4x4 a = float4x4(u.m[3], u.m[2], u.m[1], u.m[0]);")
        XCTAssertEqual(try line("float4 a = u.v * u.v;"), "float4 a = u.v * u.v;")
    }

    func testCompoundMatrixAssignmentIsExpanded() throws {
        XCTAssertEqual(try body("float4x4 a = u.m;\na *= u.n;\nreturn a[0];")[1], "a = mul(u.n, a);")
        XCTAssertEqual(try body("float4 a = u.v;\na *= u.m;\nreturn a;")[1], "a = mul(u.m, a);")
        XCTAssertEqual(try body("float4 a = u.v;\na *= u.f;\nreturn a;")[1], "a *= u.f;")
        XCTAssertEqual(try body("int a = u.i;\na += u.f;\nreturn float4(float(a));")[1], "a = int(float(a) + u.f);")
    }

    func testDiagonalMatrixConstructorUsesAHelper() throws {
        let source = "fragment float4 f() { float3x3 s = float3x3(2.0); return float4(s[1], 0.0); }"
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "f"))
        XCTAssertTrue(entry.hlsl.contains("float3x3 mtl_diagonal_float3x3(float s) { return float3x3(s, 0.0, 0.0, 0.0, s, 0.0, 0.0, 0.0, s); }"))
        XCTAssertTrue(entry.hlsl.contains("float3x3 s = mtl_diagonal_float3x3(2.0);"))
        try FXC.assertCompiles(entry, label: "emitter-diagonal")
    }

    // MARK: Constructors and conversions

    func testConstructors() throws {
        // HLSL has no one-argument vector constructor that replicates.
        XCTAssertEqual(try line("float4 a = float4(65504.0f);"), "float4 a = (float4)65504.0;")
        XCTAssertEqual(try line("int2 a = int2(0);"), "int2 a = (int2)0;")
        XCTAssertEqual(try line("float4 a = float4(1.0 - u.f);"), "float4 a = (float4)(1.0 - u.f);")
        XCTAssertEqual(try line("float4 a = float4(u.v.xyz, 1.0f);"), "float4 a = float4(u.v.xyz, 1.0);")
        XCTAssertEqual(try line("int2 a = int2(u.v.xy);"), "int2 a = int2(u.v.xy);")
        XCTAssertEqual(try line("float a = float(u.i & 1);"), "float a = float(u.i & 1);")
        XCTAssertEqual(try line("float a = (float)u.i;"), "float a = float(u.i);")
    }

    func testImplicitConversionsAreWrittenOut() throws {
        XCTAssertEqual(try line("float a = 1;"), "float a = 1.0;")
        XCTAssertEqual(try line("float a = u.i;"), "float a = float(u.i);")
        XCTAssertEqual(try line("int a = u.f;"), "int a = int(u.f);")
        XCTAssertEqual(try line("uint a = 3;"), "uint a = 3u;")
        XCTAssertEqual(try line("float3 a = u.f;"), "float3 a = (float3)u.f;")
        XCTAssertEqual(try line("float a = u.f * u.i;"), "float a = u.f * float(u.i);")
        XCTAssertEqual(try line("float a = u.i > 0 ? u.f : 1;"), "float a = u.i > 0 ? u.f : 1.0;")
        XCTAssertEqual(try body("if (u.i) { return u.v; }\nreturn float4(0.0);")[0], "if (bool(u.i)) {")
    }

    func testParenthesesFollowPrecedence() throws {
        XCTAssertEqual(try line("float a = (u.f + 1.0) * 2.0;"), "float a = (u.f + 1.0) * 2.0;")
        XCTAssertEqual(try line("float a = u.f + 1.0 * 2.0;"), "float a = u.f + 1.0 * 2.0;")
        XCTAssertEqual(try line("float a = u.f - (1.0 - 2.0);"), "float a = u.f - (1.0 - 2.0);")
        XCTAssertEqual(try line("float a = u.f / (1.0 * 2.0);"), "float a = u.f / (1.0 * 2.0);")
        XCTAssertEqual(try line("float a = -(u.f + 1.0);"), "float a = -(u.f + 1.0);")
        XCTAssertEqual(try line("float a = - -u.f;"), "float a = -(-u.f);")
        XCTAssertEqual(try line("bool a = u.f > 0.0 && u.i < 2 || u.f < -1.0;"), "bool a = (u.f > 0.0 && u.i < 2) || u.f < -1.0;")
        XCTAssertEqual(try line("float a = (u.i > 0 ? u.f : 1.0) * 2.0;"), "float a = (u.i > 0 ? u.f : 1.0) * 2.0;")
    }

    // MARK: Intrinsics and textures

    func testIntrinsicNames() throws {
        XCTAssertEqual(try line("float4 a = mix(u.v, u.v, u.f);"), "float4 a = lerp(u.v, u.v, u.f);")
        XCTAssertEqual(try line("float a = fract(u.f);"), "float a = frac(u.f);")
        XCTAssertEqual(try line("float a = dfdx(u.f) + dfdy(u.f) + fwidth(u.f);"), "float a = ddx(u.f) + ddy(u.f) + fwidth(u.f);")
        XCTAssertEqual(try line("float a = rsqrt(u.f) + saturate(u.f) + smoothstep(0.0, 1.0, u.f);"),
                       "float a = rsqrt(u.f) + saturate(u.f) + smoothstep(0.0, 1.0, u.f);")
        // HLSL's sign() returns an int.
        XCTAssertEqual(try line("float4 a = sign(u.v);"), "float4 a = float4(sign(u.v));")
        XCTAssertEqual(try body("if (u.f > 0.0) { discard_fragment(); }\nreturn u.v;")[1], "discard;")
    }

    func testCopysignHelperIsExactAndCompiles() throws {
        let source = "fragment float4 f(constant float4 &v [[buffer(0)]]) { return float4(copysign(v.x, v.y), copysign(v.xy, v.zw), isfinite(v.x) ? 1.0 : 0.0); }"
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "f"))
        XCTAssertTrue(entry.hlsl.contains("float mtl_copysign(float x, float y) {"))
        XCTAssertTrue(entry.hlsl.contains("float2 mtl_copysign(float2 x, float2 y) {"))
        XCTAssertTrue(entry.hlsl.contains("asfloat((asuint(x) & 0x7fffffffu) | (asuint(y) & 0x80000000u))"))
        try FXC.assertCompiles(entry, label: "emitter-copysign")
    }

    func testTextureReadsBecomeLoad() throws {
        XCTAssertEqual(try line("float4 a = tex.read(uint2(1, 2));"), "float4 a = tex.Load(int3(uint2(1, 2), 0));")
        XCTAssertEqual(try line("float2 a = tex.read(uint2(u.v.xy), 1).rg;"), "float2 a = tex.Load(int3(uint2(u.v.xy), 1u)).rg;")
        let source = "fragment float4 f(texture2d<float, access::read> t [[texture(2)]]) { return float4(float(t.get_width()), float(t.get_height()), 0.0, 0.0); }"
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "f"))
        XCTAssertTrue(entry.hlsl.contains("Texture2D<float4> mtl_texture2 : register(t2);"))
        XCTAssertTrue(entry.hlsl.contains("mtl_get_width_float(t, 0u)"))
        XCTAssertTrue(entry.hlsl.contains("t.GetDimensions(level, width, height, levels);"))
        try FXC.assertCompiles(entry, label: "emitter-texture-size")
    }

    // MARK: Names

    func testNamesHLSLReservesAreRenamed() throws {
        let source = """
            struct V { float4 position [[position]]; float sample; };
            static float lerp(float line, float point) { return line + point; }
            fragment float4 f(V in [[stage_in]]) {
                float out = lerp(in.sample, 1.0);
                float matrix = mix(out, 2.0, 0.5);
                float frac = fract(matrix);
                return float4(out, matrix, frac, in.position.x);
            }
            """
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "f"))
        for expected in [
            "float sample_;",
            "float lerp_(float line_, float point_) {",
            "float out_ = lerp_(in_.sample_, 1.0);",
            "float matrix_ = lerp(out_, 2.0, 0.5);",
            "float frac_ = frac(matrix_);",
            "return float4(out_, matrix_, frac_, in_.position.x);",
        ] {
            XCTAssertTrue(entry.hlsl.contains(expected), "missing: \(expected)\n\(entry.hlsl)")
        }
        try FXC.assertCompiles(entry, label: "emitter-names")
    }

    func testARenameNeverCollidesWithAnotherName() throws {
        let source = "fragment float4 f() { float in = 1.0; float in_ = 2.0; float mtl_out = 3.0; return float4(in, in_, mtl_out, 0.0); }"
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "f"))
        XCTAssertTrue(entry.hlsl.contains("float in__ = 1.0;"))
        XCTAssertTrue(entry.hlsl.contains("float in_ = 2.0;"))
        XCTAssertTrue(entry.hlsl.contains("return float4(in__, in_, user_mtl_out, 0.0);"))
        try FXC.assertCompiles(entry, label: "emitter-rename-collision")
    }

    // MARK: Statements

    func testForLoopsGetTheirOwnScopeAndArraysAreZeroFilled() throws {
        let lines = try body("""
            float3 polygon[4] = { u.v.xyz, u.v.yzx };
            float total = 0.0;
            for (int k = 0; k < 4; ++k) { total += polygon[k].x; }
            for (int k = 0; k < 2; ++k) { total += polygon[k].y; }
            return float4(total);
            """)
        XCTAssertEqual(lines[0], "float3 polygon[4] = { u.v.xyz, u.v.yzx, (float3)0, (float3)0 };")
        // fxc scopes a `for` variable to the enclosing block, so each loop is wrapped.
        XCTAssertEqual(Array(lines[2...6]), ["{", "for (int k = 0; k < 4; ++k) {", "total += polygon[k].x;", "}", "}"])
        XCTAssertEqual(lines.filter { $0 == "for (int k = 0; k < 2; ++k) {" }.count, 1)
    }

    func testEarlyReturnsBecomeIfElse() throws {
        XCTAssertEqual(try body("if (u.i == 0) { return u.v; }\nif (u.i == 1) { return u.v * 2.0; }\nreturn float4(0.0);"), [
            "if (u.i == 0) {", "return u.v;", "} else if (u.i == 1) {", "return u.v * 2.0;", "} else {", "return (float4)0.0;", "}",
        ])
        let lines = try body("""
            if (u.i == 0) { return u.v; }
            float scale = u.f * 2.0;
            if (u.i == 1) { return u.v * scale; }
            if (u.i == 2) { scale += 1.0; }
            return float4(scale);
            """)
        XCTAssertEqual(lines, [
            "if (u.i == 0) {", "return u.v;", "} else {", "float scale = u.f * 2.0;",
            "if (u.i == 1) {", "return u.v * scale;", "} else {",
            "if (u.i == 2) {", "scale += 1.0;", "}", "return (float4)scale;", "}", "}",
        ])
        // An `if` that does not return, or that already has an `else`, is left alone.
        XCTAssertEqual(try body("float a = 0.0;\nif (u.i == 0) { a = 1.0; }\nif (u.i == 1) { return u.v; } else { a = 2.0; }\nreturn float4(a);"), [
            "float a = 0.0;", "if (u.i == 0) {", "a = 1.0;", "}", "if (u.i == 1) {", "return u.v;", "} else {", "a = 2.0;", "}", "return (float4)a;",
        ])
    }

    func testAnEarlyReturnAfterATextureSizeQueryDoesNotTripFxc() throws {
        // Written with a bare early return, fxc reports X4000 (use of potentially
        // uninitialized variable) here, wrongly. The if/else form avoids it.
        let source = """
            fragment float4 f(texture2d<float, access::read> t [[texture(0)]], constant int &mode [[buffer(0)]]) {
                if (mode == 0) { return float4(float(t.get_width()), float(t.get_height()), 0.0, 0.0); }
                return t.read(uint2(1u, 2u));
            }
            """
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "f"))
        XCTAssertTrue(entry.hlsl.contains("} else {"))
        try FXC.assertCompiles(entry, label: "emitter-early-return")
    }

    func testLiteralFormsLoopsAndReferenceParametersCompile() throws {
        // Every literal spelling C allows, a constant defined from another, the
        // three loops, `inout` through a struct with an array, and the integer operators.
        let source = """
            constant float kBase = 2.;
            constant float kScaled = kBase * .5 + 1e-8 + 1.0e-5f + 9.536743e-07 + 1e3;
            constant int kMask = 0x1F;
            struct Pair { float2 a; float2 b[2]; };
            static float total(Pair p) { return p.a.x + p.b[1].y; }
            static void bump(thread Pair &p, float by) { p.a += by; p.b[0] = p.a; }
            fragment float4 f(constant float4 &v [[buffer(0)]]) {
                Pair p;
                p.a = v.xy; p.b[0] = v.zw; p.b[1] = v.wz;
                bump(p, kScaled);
                int count = 0;
                uint bits = 3u;
                while (count < 3) { ++count; bits <<= 1u; }
                do { count--; } while (count > 0 && bits != 0u);
                for (uint i = 0; i < 2u; i++) { p.a[i] += float(i); }
                float folded = (count & kMask) == 0 ? total(p) : -total(p);
                return float4(folded, float(bits >> 2u), float(~count), float(-count % 3));
            }
            """
        let entry = try XCTUnwrap(ShaderTranslator.translate(source).entryPoint(named: "f"))
        for expected in [
            "static const float kScaled = kBase * .5 + 1e-8 + 1.0e-5 + 9.536743e-07 + 1e3;",
            "static const int kMask = 0x1F;",
            "void bump(inout Pair p, float by) {",
            "for (uint i = 0u; i < 2u; i++) {",
            "} while (count > 0 && bits != 0u);",
        ] {
            XCTAssertTrue(entry.hlsl.contains(expected), "missing: \(expected)\n\(entry.hlsl)")
        }
        try FXC.assertCompiles(entry, label: "emitter-kitchen-sink")
    }

    // MARK: The binding map

    func testBindingsOfTheCorpus() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))

        let maskVertex = try XCTUnwrap(library.entryPoint(named: "cad_mask_vertex"))
        XCTAssertEqual(maskVertex.profile, "vs_5_0")
        XCTAssertEqual(maskVertex.bindings.map(\.name), ["positions", "u"])
        // `const device packed_float3 *` with [[buffer(0)]]: vertex pulling, a shader resource above the textures.
        XCTAssertEqual(maskVertex.bindings[0].kind, .structuredBuffer(elementType: "packed_float3", stride: 12))
        XCTAssertEqual(maskVertex.bindings[0].register, "t96")
        XCTAssertEqual(maskVertex.bindings[0].metalIndex, 0)
        XCTAssertEqual(maskVertex.bindings[1].register, "b1")
        XCTAssertEqual(maskVertex.bindings[1].slot, 1)
        XCTAssertTrue(maskVertex.hlsl.contains("StructuredBuffer<float3> mtl_buffer0 : register(t96);"))
        XCTAssertTrue(maskVertex.hlsl.contains("cbuffer mtl_cbuffer1 : register(b1) {"))

        // The same Metal index in the two stages is two independent Direct3D slots.
        let quad = try XCTUnwrap(library.entryPoint(named: "cad_quad"))
        let contour = try XCTUnwrap(library.entryPoint(named: "cad_contour"))
        XCTAssertEqual(quad.bindings.map(\.register), ["b0"])
        XCTAssertEqual(contour.bindings.map(\.register), ["t0", "b0"])
        XCTAssertEqual(contour.bindings[0].kind, .texture2D(elementType: "float"))

        let partial = try XCTUnwrap(library.entryPoint(named: "cad_partial_composite"))
        XCTAssertEqual(partial.bindings.map(\.name), ["accumulated", "revealage", "decorations", "horizontal", "u", "decorated"])
        XCTAssertEqual(partial.bindings.map(\.register), ["t0", "t1", "t2", "t3", "b0", "b1"])
    }

    func testStageInterfaceOfTheCorpus() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        let maskVertex = try XCTUnwrap(library.entryPoint(named: "cad_mask_vertex"))
        XCTAssertEqual(maskVertex.inputs, [StageField(name: "vid", type: "uint", semantic: "SV_VertexID")])
        XCTAssertEqual(maskVertex.outputs, [
            StageField(name: "position", type: "float4", semantic: "SV_Position"),
            StageField(name: "sectionDistance", type: "float", semantic: "TEXCOORD0"),
        ])
        let maskFragment = try XCTUnwrap(library.entryPoint(named: "cad_mask_fragment"))
        XCTAssertEqual(maskFragment.inputs, maskVertex.outputs)
        XCTAssertEqual(maskFragment.outputs, [StageField(name: "", type: "float4", semantic: "SV_Target0")])
        XCTAssertTrue(maskFragment.hlsl.contains("float4 cad_mask_fragment(mtl_cad_mask_fragment_in mtl_in) : SV_Target0 {"))
        XCTAssertFalse(maskVertex.needsPointExpansion)
    }

    func testPointSizeTravelsAfterThePositionAndIsReported() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        let pointVertex = try XCTUnwrap(library.entryPoint(named: "cad_point_vertex"))
        XCTAssertTrue(pointVertex.needsPointExpansion)
        XCTAssertEqual(pointVertex.pointSizeMember, "size")
        XCTAssertTrue(pointVertex.hlsl.contains("out_.size = 1.0;"))
        // The stage output carries it as PSIZE after the position, where no fragment input reaches it.
        XCTAssertTrue(pointVertex.hlsl.contains("""
            struct mtl_cad_point_vertex_out {
                float sectionDistance : TEXCOORD0;
                float4 position : SV_Position;
                float mtl_point_size : PSIZE;
            };
            """))
        XCTAssertTrue(pointVertex.hlsl.contains("mtl_out.mtl_point_size = mtl_result.size;"))
        // The varyings still line up with cad_mask_fragment's.
        XCTAssertEqual(pointVertex.outputs, library.entryPoint(named: "cad_mask_fragment")?.inputs)
        // A geometry shader expands the points.
        let expansion = try XCTUnwrap(pointVertex.pointExpansion)
        XCTAssertTrue(expansion.contains("void mtl_expand_points(point mtl_point_in mtl_in[1], inout TriangleStream<mtl_point_out> mtl_stream) {"))
        XCTAssertTrue(expansion.contains("mtl_vertex.sectionDistance = mtl_in[0].sectionDistance;"))
        XCTAssertFalse(expansion.contains("mtl_vertex.mtl_point_size"))
        let result = try FXC.compile(hlsl: expansion, entryPoint: ShaderTranslator.pointExpansionEntryPoint, profile: "gs_5_0",
                                     label: "cad_point_vertex-expansion")
        XCTAssertEqual(result.exitCode, 0, result.output)
        XCTAssertEqual(result.warnings, [])
        XCTAssertNil(library.entryPoint(named: "cad_mask_vertex")?.pointExpansion)
    }

    func testSamplersAndSample() throws {
        let source = """
            struct V { float4 position [[position]]; float2 uv; };
            fragment float4 f(V in [[stage_in]], texture2d<float> image [[texture(2)]], sampler filter [[sampler(3)]]) {
                return image.sample(filter, in.uv);
            }
            vertex V v(uint id [[vertex_id]], texture2d<float> image [[texture(0)]], sampler filter [[sampler(0)]]) {
                V out; out.position = image.sample(filter, float2(0.0)); out.uv = float2(0.0); return out;
            }
            """
        XCTAssertEqual(translationError(source)?.message, "'sample' is only available in a fragment function, but vertex function 'v' reaches it")
        let library = try ShaderTranslator.translate(source.components(separatedBy: "vertex V v")[0])
        let entry = try XCTUnwrap(library.entryPoint(named: "f"))
        XCTAssertEqual(entry.bindings.map(\.kind), [.texture2D(elementType: "float"), .sampler])
        XCTAssertEqual(entry.bindings.map(\.register), ["t2", "s3"])
        XCTAssertTrue(entry.hlsl.contains("SamplerState mtl_sampler3 : register(s3);"))
        XCTAssertTrue(entry.hlsl.contains("image.Sample(filter, in_.uv)"), entry.hlsl)
        try FXC.assertCompiles(entry, label: "sampler-fragment")
        XCTAssertEqual(translationError("fragment float4 f(sampler s [[sampler(16)]]) { return float4(0.0); }")?.message,
                       "sampler index 16 exceeds Direct3D 11's 16 sampler slots")
    }

    func testVertexIDCountsFromTheDrawsFirstVertex() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        let maskVertex = try XCTUnwrap(library.entryPoint(named: "cad_mask_vertex"))
        XCTAssertTrue(maskVertex.usesDrawParameters)
        XCTAssertTrue(maskVertex.hlsl.contains("ByteAddressBuffer mtl_draw_parameters : register(t127);"))
        XCTAssertTrue(maskVertex.hlsl.contains("(mtl_vertex_id + mtl_draw_parameters.Load(0))"))
        XCTAssertFalse(try XCTUnwrap(library.entryPoint(named: "cad_contour")).usesDrawParameters)
    }

    func testPositionGoesLastSoThatAFragmentInputMayOmitMembers() throws {
        let source = """
            struct V { float4 position [[position]]; float2 uv; float3 normal; };
            struct F { float2 uv; };
            vertex V v(uint id [[vertex_id]]) { V out; out.position = float4(0.0); out.uv = float2(0.0); out.normal = float3(0.0); return out; }
            fragment float4 f(F in [[stage_in]]) { return float4(in.uv, 0.0, 1.0); }
            """
        let library = try ShaderTranslator.translate(source)
        let vertex = try XCTUnwrap(library.entryPoint(named: "v"))
        let members = vertex.hlsl.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains(" : ") && $0.hasSuffix(";") && !$0.contains("register(") }
        XCTAssertEqual(members, ["float2 uv : TEXCOORD0;", "float3 normal : TEXCOORD1;", "float4 position : SV_Position;"])
        XCTAssertEqual(library.entryPoint(named: "f")?.inputs, [StageField(name: "uv", type: "float2", semantic: "TEXCOORD0")])
    }

    func testEveryPipelineLADBuildsLinks() throws {
        // The eight pairs in CADViewportPasses.Pipelines.
        let pipelines = [
            ("cad_mask_vertex", "cad_mask_fragment"), ("cad_point_vertex", "cad_mask_fragment"), ("cad_mask_vertex", "cad_mask_fragment"),
            ("cad_quad", "cad_contour"), ("cad_quad", "cad_highlight_horizontal"), ("cad_quad", "cad_highlight_overlay"),
            ("cad_quad", "cad_translucent_composite"), ("cad_quad", "cad_partial_composite"),
        ]
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        for (vertexName, fragmentName) in pipelines {
            let vertex = try XCTUnwrap(library.entryPoint(named: vertexName))
            let fragment = try XCTUnwrap(library.entryPoint(named: fragmentName))
            XCTAssertEqual(ShaderTranslator.linkErrors(vertex: vertex, fragment: fragment), [], "\(vertexName) + \(fragmentName)")
        }
        let program = try SceneKitShaderHost.translate(modifiers: [
            .geometry: Fixtures.modifier("stroke.geometry"), .fragment: Fixtures.modifier("stroke-section-clipping.fragment"),
        ])
        XCTAssertEqual(ShaderTranslator.linkErrors(vertex: program.vertex, fragment: program.fragment), [])
    }

    func testAPairThatWouldMislinkIsReported() throws {
        let source = """
            struct V { float4 position [[position]]; float2 uv; float3 normal; };
            struct Leading { float4 position [[position]]; float2 uv; };
            struct Skipping { float4 position [[position]]; float3 normal; };
            struct Extra { float2 uv; float3 normal; float fog; };
            vertex V v(uint id [[vertex_id]]) { V out; out.position = float4(0.0); out.uv = float2(0.0); out.normal = float3(0.0); return out; }
            fragment float4 leading(Leading in [[stage_in]]) { return float4(in.uv, 0.0, 1.0); }
            fragment float4 skipping(Skipping in [[stage_in]]) { return float4(in.normal, 1.0); }
            fragment float4 extra(Extra in [[stage_in]]) { return float4(in.normal, in.fog); }
            """
        let library = try ShaderTranslator.translate(source)
        let vertex = try XCTUnwrap(library.entryPoint(named: "v"))
        func errors(_ name: String) throws -> [String] {
            ShaderTranslator.linkErrors(vertex: vertex, fragment: try XCTUnwrap(library.entryPoint(named: name)))
        }
        XCTAssertEqual(try errors("leading"), [])
        // Metal would hand `normal` to the fragment by name. Numbered per entry point it is TEXCOORD0, which is `uv`.
        XCTAssertEqual(try errors("skipping"), ["fragment input 'float3 normal' of 'skipping' would receive 'float2 uv' from 'v': both are TEXCOORD0"])
        XCTAssertEqual(try errors("extra"), ["fragment input 'fog' (TEXCOORD2) of 'extra' has no counterpart in the output of 'v'"])
        XCTAssertEqual(ShaderTranslator.linkErrors(vertex: try XCTUnwrap(library.entryPoint(named: "leading")), fragment: vertex),
                       ["'leading' is not a vertex function"])
    }

    func testVertexAttributesAndFragmentColors() throws {
        let source = """
            struct In { float3 position [[attribute(0)]]; float2 uv [[attribute(3)]]; };
            struct V { float4 position [[position]]; float2 uv; int layer [[flat]]; };
            struct Out { float4 color [[color(0)]]; float4 extra [[color(2)]]; };
            vertex V v(In in [[stage_in]], uint instance [[instance_id]]) {
                V out; out.position = float4(in.position, 1.0); out.uv = in.uv; out.layer = int(instance); return out;
            }
            fragment Out f(V in [[stage_in]], bool front [[front_facing]]) {
                Out out; out.color = float4(in.uv, float(in.layer), front ? 1.0 : 0.0); out.extra = in.position; return out;
            }
            """
        let library = try ShaderTranslator.translate(source)
        let vertex = try XCTUnwrap(library.entryPoint(named: "v"))
        XCTAssertEqual(vertex.inputs.map(\.semantic), ["ATTRIBUTE0", "ATTRIBUTE3", "SV_InstanceID"])
        XCTAssertTrue(vertex.hlsl.contains("nointerpolation int layer : TEXCOORD1;"))
        let fragment = try XCTUnwrap(library.entryPoint(named: "f"))
        XCTAssertEqual(fragment.outputs.map(\.semantic), ["SV_Target0", "SV_Target2"])
        XCTAssertEqual(fragment.inputs.map(\.semantic), ["SV_Position", "TEXCOORD0", "TEXCOORD1", "SV_IsFrontFace"])
        try FXC.assertCompiles(vertex, label: "emitter-attributes-vertex")
        try FXC.assertCompiles(fragment, label: "emitter-attributes-fragment")
    }

    func testOnlyReachableFunctionsAndStructsAreEmitted() throws {
        let library = try ShaderTranslator.translate(Fixtures.text("shaderSource.metal"))
        let quad = try XCTUnwrap(library.entryPoint(named: "cad_quad")).hlsl
        XCTAssertFalse(quad.contains("cad_mask_clip"))
        XCTAssertFalse(quad.contains("CADHighlightUniforms"))
        let overlay = try XCTUnwrap(library.entryPoint(named: "cad_highlight_overlay")).hlsl
        for name in ["cad_scale", "cad_radius", "cad_distances", "cad_layer", "cad_highlight"] {
            XCTAssertTrue(overlay.contains(" \(name)("), name)
        }
        XCTAssertTrue(overlay.contains("void cad_layer(inout float3 color, inout float transmittance, float4 layer, float coverage) {"))
        XCTAssertFalse(overlay.contains("cad_mask_section_distance"))
    }

    // MARK: Entry-point rejections

    func testEntryPointRejections() {
        let position = "struct V { float4 position [[position]]; };\n"
        XCTAssertEqual(translationError(position + "vertex V v(uint id [[vertex_id]]) { V out; out.position = float4(fwidth(1.0)); return out; }")?.message,
                       "'fwidth' is only available in a fragment function, but vertex function 'v' reaches it")
        XCTAssertEqual(translationError("static void drop() { discard_fragment(); }\n" + position
                                        + "vertex V v(uint id [[vertex_id]]) { V out; out.position = float4(0.0); drop(); return out; }")?.message,
                       "'discard_fragment' is only available in a fragment function, but vertex function 'v' reaches it")
        XCTAssertEqual(translationError("fragment float4 f(float4 color) { return color; }")?.message,
                       "parameter 'color' of fragment function 'f' has no attribute")
        XCTAssertEqual(translationError("fragment float4 f(constant float4 &a [[buffer(14)]]) { return a; }")?.message,
                       "buffer index 14 exceeds Direct3D 11's 14 constant-buffer slots")
        XCTAssertEqual(translationError("fragment float4 f(constant float4 &a [[buffer(1)]], constant float4 &b [[buffer(1)]]) { return a + b; }")?.message,
                       "parameter 'b' reuses a binding index already taken in 'f'")
        XCTAssertEqual(translationError("fragment float4 f(float4 a [[buffer(0)]]) { return a; }")?.message,
                       "[[buffer]] parameter 'a' must be 'constant T &' or 'const device T *'")
        XCTAssertEqual(translationError("fragment float4 f(uint id [[vertex_id]]) { return float4(0.0); }")?.message,
                       "[[vertex_id]] is only valid in a vertex function")
        XCTAssertEqual(translationError("vertex float4 v(uint id [[vertex_id]]) { return float4(0.0); }")?.message,
                       "vertex function 'v' must return a struct with a [[position]] member")
        XCTAssertEqual(translationError("struct V { float2 uv; };\nvertex V v(uint id [[vertex_id]]) { V out; out.uv = float2(0.0); return out; }")?.message,
                       "vertex function 'v' returns 'V', which has no [[position]] member")
        XCTAssertEqual(translationError("struct P { float3 a; float3 b; };\n" + position
                                        + "vertex V v(const device P *items [[buffer(0)]], uint id [[vertex_id]]) { V out; out.position = float4(items[id].a, 1.0); return out; }")?.message,
                       "unsupported element type 'P' for buffer 'items'; only numeric scalars and vectors can be read through a pointer")
        XCTAssertEqual(translationError("fragment float4 f() { return float4(1.0, (discard_fragment(), 2.0), 3.0, 4.0); }")?.message,
                       "'discard_fragment()' must be a statement of its own")
    }
}
